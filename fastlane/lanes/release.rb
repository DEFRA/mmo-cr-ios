platform :ios do
  desc "Compile the app ONCE with its bundle identity and keep the signed archive. No stage config, no upload."
  lane :compile do |options|
    app = CrRelease.app!(options[:app])
    version = CrRelease::Version.read
    team_id = ENV.fetch("APPLE_TEAM_ID")
    profile_name = sync_signing(app_identifier: app[:app_identifier])

    FileUtils.rm_rf(CrRelease::RELEASE_DIR)
    FileUtils.mkdir_p(CrRelease::RELEASE_DIR)
    archive = CrRelease::ARCHIVE_PATH

    build_app(
      project: CrRelease::PROJECT,
      scheme: app[:scheme],
      configuration: app[:configuration],
      archive_path: archive,
      skip_package_ipa: true,
      clean: true,
      xcargs: CrRelease::Signing.xcargs(team_id, profile_name, app)
    )
    CrRelease::Archive.expect_app!(archive, app)

    # Proves Config/Base.xcconfig carried version.properties into the app (ADR-0031).
    app_plist = CrRelease::Archive.app_plist(archive)
    compiled = %w[CFBundleShortVersionString CFBundleVersion].map { |key| CrRelease::Plist.read(app_plist, key) }
    expected = [version.marketing, version.build.to_s]
    UI.user_error!("Archive version #{compiled} does not match version.properties #{expected}") unless compiled == expected

    commit = ENV["GITHUB_SHA"].to_s[0, 7]
    CrRelease::Plist.set_string(app_plist, "GitCommitSHA", commit) unless commit.empty?

    uuids = CrRelease::Archive.mach_o_uuids(CrRelease::Archive.app_path(archive))
    File.write(CrRelease::UUIDS_PATH, JSON.generate(uuids))
    UI.success("#{app[:app_identifier]} #{version.marketing} (#{version.build}) compiled")
  end

  desc "Package the compiled archive with this Environment's stage config as build N.R.0 and upload it to TestFlight."
  lane :upload_internal do |options|
    app = CrRelease.app!(options[:app])
    stage = options[:stage] || options[:app]
    config = CrRelease::AppConfig.from_env!(ENV.fetch("CR_APP_CFG_VARS", ""))
    team_id = ENV.fetch("APPLE_TEAM_ID")
    groups = app[:external_on_upload] ? CrRelease::TestFlight.external_groups!(ENV["ASC_EXTERNAL_TESTING_GROUPS"]) : []

    version = CrRelease::Version.read
    CrRelease::ReleaseTag.expect_matches!(ENV["GITHUB_REF_NAME"], version)
    revision = CrRelease::Version.revision!
    build_number = CrRelease::Version.internal_build(version.build, revision)

    archive = CrRelease.expect_archive!
    CrRelease::Archive.expect_app!(archive, app)
    app_plist = CrRelease::Archive.app_plist(archive)
    archived_build = CrRelease::Plist.read(app_plist, "CFBundleVersion")
    UI.user_error!("Archive build '#{archived_build}' is not the compiled build #{version.build}") unless archived_build == version.build.to_s
    uuids = JSON.parse(File.read(CrRelease::UUIDS_PATH))
    summary = { "Tag" => version.tag, "Stage" => stage, "App" => app[:app_identifier], "Config revision" => revision,
                "Build" => "#{version.marketing} (#{build_number})" }
    changelog = "Version #{version.marketing} (#{build_number}), config revision #{revision}"

    api_key = asc_api_key
    if app[:app_store]
      CrRelease::AppStore.status!(app[:app_identifier], marketing: version.marketing,
                                                        external_build: CrRelease::Version.external_build(version.build, revision))
    end

    existing = CrRelease::TestFlight.existing_build(app[:app_identifier], version.marketing, build_number)
    if existing
      unless groups.empty?
        upload_to_testflight(api_key: api_key, app_identifier: app[:app_identifier], distribute_only: true,
                             app_version: version.marketing, build_number: existing, app_platform: "ios",
                             distribute_external: true, groups: groups, notify_external_testers: true, changelog: changelog)
      end
      # The promotion stage's leak check reads the internal config from this archive.
      CrRelease::Plist.write_json(app_plist, CrRelease::AppConfig::PLIST_KEY, config.values)
      CrRelease::Archive.set_build_number(archive, build_number)
      message = CrRelease::Report.skip_message(app_identifier: app[:app_identifier], build_number: existing,
                                               revision: revision, where: "in TestFlight")
      CrRelease::Report.warn_run("#{stage} skipped: build #{existing} already in TestFlight", message)
      CrRelease::Report.append_summary("Release #{stage}", summary.merge("Result" => "⚠️ SKIPPED: already in TestFlight",
                                                                          "Note" => message))
      next
    end

    profile_name = sync_signing(app_identifier: app[:app_identifier], api_key: api_key)
    ipa, exported_app = export_package(
      archive: archive, name: "internal", config: config, build_number: build_number,
      team_id: team_id, profile_name: profile_name, app: app
    )
    CrRelease::PackageChecks.verify!(exported_app, app: app, config: config, build_number: build_number, uuids: uuids)

    # Explicit platform: fastlane#30850 can pass altool an empty -t on Xcode 27.
    upload = { api_key: api_key, ipa: ipa, app_identifier: app[:app_identifier], app_platform: "ios" }
    if groups.empty?
      upload_to_testflight(**upload, distribute_external: false, skip_waiting_for_build_processing: true)
    else
      upload_to_testflight(
        **upload, distribute_external: true, groups: groups, notify_external_testers: true,
        # Shown to external testers as "What to Test"; Apple requires it for external distribution.
        changelog: changelog, skip_waiting_for_build_processing: false
      )
    end
    result = "internal TestFlight#{" and external #{groups.join(', ')}" unless groups.empty?}"
    CrRelease::Report.append_summary("Release #{stage}", summary.merge("Result" => "uploaded to #{result}"))
    UI.success("#{app[:app_identifier]} build #{build_number} -> #{result}")
  end

  desc "Re-package the kept archive with this Environment's stage config as build N.R.1 and send it to external TestFlight. No recompile."
  lane :promote_external do |options|
    app = CrRelease.app!(options[:app])
    stage = options[:stage] || options[:app]
    config = CrRelease::AppConfig.from_env!(ENV.fetch("CR_APP_CFG_VARS", ""))
    team_id = ENV.fetch("APPLE_TEAM_ID")
    groups = CrRelease::TestFlight.external_groups!(ENV["ASC_EXTERNAL_TESTING_GROUPS"])

    version = CrRelease::Version.read
    CrRelease::ReleaseTag.expect_matches!(ENV["GITHUB_REF_NAME"], version)
    revision = CrRelease::Version.revision!
    internal_build = CrRelease::Version.internal_build(version.build, revision)
    external_build = CrRelease::Version.external_build(version.build, revision)

    archive = CrRelease.expect_archive!
    CrRelease::Archive.expect_app!(archive, app)
    app_plist = CrRelease::Archive.app_plist(archive)
    archived_build = CrRelease::Plist.read(app_plist, "CFBundleVersion")
    UI.user_error!("Archive build '#{archived_build}' is not this run's internal build #{internal_build}") unless archived_build == internal_build
    internal_only_hosts =
      config.url_hosts(CrRelease::Plist.read_json(app_plist, CrRelease::AppConfig::PLIST_KEY)) - config.url_hosts
    uuids = JSON.parse(File.read(CrRelease::UUIDS_PATH))
    summary = { "Tag" => version.tag, "Stage" => stage, "App" => app[:app_identifier], "Config revision" => revision,
                "Build" => "#{version.marketing} (#{external_build})" }

    api_key = asc_api_key
    CrRelease::AppStore.status!(app[:app_identifier], marketing: version.marketing, external_build: external_build) if app[:app_store]
    distribution = {
      api_key: api_key,
      app_identifier: app[:app_identifier],
      distribute_external: true,
      groups: groups,
      # Shown to external testers as "What to Test"; Apple requires it for external distribution.
      changelog: "Version #{version.marketing} (#{external_build}), config revision #{revision}",
      notify_external_testers: true
    }

    existing = CrRelease::TestFlight.existing_build(app[:app_identifier], version.marketing, external_build)
    if existing
      # Only a package that passed every check below is ever uploaded, so a re-run just finishes distribution.
      upload_to_testflight(
        **distribution, distribute_only: true, app_version: version.marketing, build_number: existing,
        app_platform: "ios"
      )
      message = CrRelease::Report.skip_message(app_identifier: app[:app_identifier], build_number: existing,
                                               revision: revision, where: "in TestFlight")
      CrRelease::Report.warn_run("#{stage} skipped upload: build #{existing} already in TestFlight", message)
      CrRelease::Report.append_summary("Release #{stage}",
                                       summary.merge("Result" => "⚠️ SKIPPED upload: distributed the earlier build #{existing}",
                                                     "Note" => message))
      next
    end

    profile_name = sync_signing(app_identifier: app[:app_identifier], api_key: api_key)
    ipa, exported_app = export_package(
      archive: archive, name: "external", config: config, build_number: external_build,
      team_id: team_id, profile_name: profile_name, app: app
    )
    CrRelease::PackageChecks.verify!(exported_app, app: app, config: config, build_number: external_build, uuids: uuids)
    CrRelease::PackageChecks.expect_no_leaks!(exported_app, internal_only_hosts)

    upload_to_testflight(**distribution, ipa: ipa, app_platform: "ios", skip_waiting_for_build_processing: false)
    CrRelease::Report.append_summary("Release #{stage}", summary.merge("Result" => "uploaded to external TestFlight #{groups.join(', ')}"))
    UI.success("#{app[:app_identifier]} build #{external_build} -> external TestFlight #{groups} " \
               "(same compiled code as build #{internal_build})")
  end

  desc "Submit this run's external build N.R.1 (the upload sanity testers used) for App Review. No packaging or signing."
  lane :submit_app_store do |options|
    app = CrRelease.app!(options[:app])
    UI.user_error!("#{app[:app_identifier]} is not released to the App Store") unless app[:app_store]
    version = CrRelease::Version.read
    CrRelease::ReleaseTag.expect_matches!(ENV["GITHUB_REF_NAME"], version)
    revision = CrRelease::Version.revision!
    external_build = CrRelease::Version.external_build(version.build, revision)
    summary = { "Tag" => version.tag, "App" => app[:app_identifier], "Config revision" => revision,
                "Build" => "#{version.marketing} (#{external_build})" }

    api_key = asc_api_key
    status = CrRelease::AppStore.status!(app[:app_identifier], marketing: version.marketing, external_build: external_build)
    if status == :this_build
      CrRelease::Report.warn_run("production skipped: #{version.marketing} (#{external_build}) already submitted",
                                 "#{version.marketing} (#{external_build}) was already submitted for App Review; nothing was resubmitted.")
      CrRelease::Report.append_summary("Production", summary.merge("Result" => "⚠️ SKIPPED: already submitted"))
      next
    end

    existing = CrRelease::TestFlight.existing_build(app[:app_identifier], version.marketing, external_build)
    unless existing
      UI.user_error!("Build #{version.marketing} (#{external_build}) is not in App Store Connect for #{app[:app_identifier]}; " \
                     "promote it to external TestFlight first")
    end

    # Release type and phased release are only applied on the metadata path, so point it at an empty folder.
    metadata = File.join(CrRelease::RELEASE_DIR, "no-metadata")
    FileUtils.mkdir_p(metadata)
    upload_to_app_store(
      api_key: api_key,
      app_identifier: app[:app_identifier],
      app_version: version.marketing,
      build_number: existing,
      metadata_path: metadata,
      skip_binary_upload: true,
      skip_screenshots: true,
      submit_for_review: true,
      automatic_release: false,
      phased_release: true,
      force: true,
      # Precheck cannot run its in-app purchase rule with an API key.
      run_precheck_before_submit: false,
      submission_information: { export_compliance_uses_encryption: false }
    )
    CrRelease::Report.append_summary("Production", summary.merge("Result" => "submitted for App Review (release stays manual)"))
    UI.success("#{app[:app_identifier]} #{version.marketing} (#{existing}) submitted for App Review; release stays manual")
  end
end
