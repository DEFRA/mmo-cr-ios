module CrRelease
  # A marketing version that has been submitted or published can never take another build (ADR-0031).
  module AppStore
    # App Store Connect appVersionState values in which the version has not been submitted, so a new build is allowed.
    OPEN_STATES = %w[PREPARE_FOR_SUBMISSION DEVELOPER_REJECTED REJECTED METADATA_REJECTED INVALID_BINARY].freeze

    module_function

    # versions: [{ state:, build: }] for this marketing version. :open, or :this_build when the version was
    # submitted with this run's external build (a re-run); any other submission stops the release.
    def submission_status!(versions, marketing:, external_build:)
      closed = versions.reject { |version| OPEN_STATES.include?(version[:state]) }
      return :open if closed.empty?

      same = Version.equivalent_builds(external_build)
      return :this_build if closed.all? { |version| same.include?(version[:build].to_s) }

      states = closed.map { |version| "#{version[:state]} with build #{version[:build] || 'none'}" }.join(", ")
      CrRelease.fail!("Version #{marketing} has already been submitted or published (#{states}). A build that has " \
                      "already been submitted or published cannot be updated with the same marketing version: raise " \
                      "MARKETING_VERSION in version.properties and release the new tag.")
    end

    # Needs the App Store Connect API key to be set first.
    def status!(app_identifier, marketing:, external_build:)
      asc_app = Spaceship::ConnectAPI::App.find(app_identifier) ||
                CrRelease.fail!("No App Store Connect app for #{app_identifier}")
      versions = asc_app.get_app_store_versions(
        filter: { versionString: marketing, platform: Spaceship::ConnectAPI::Platform::IOS }, includes: "build"
      ).map { |version| { state: version.app_version_state || version.app_store_state, build: version.build&.version } }
      submission_status!(versions, marketing: marketing, external_build: external_build)
    end
  end
end
