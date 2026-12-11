module CrRelease
  module TestFlight
    module_function

    def external_groups!(value)
      groups = value.to_s.split(",").map(&:strip).reject(&:empty?)
      CrRelease.fail!("ASC_EXTERNAL_TESTING_GROUPS is empty") if groups.empty?
      groups
    end

    # The uploaded build number equal to build_number (App Store Connect reads 40.1 as 40.1.0), or nil.
    # Needs the App Store Connect API key to be set first.
    def existing_build(app_identifier, version, build_number)
      asc_app = Spaceship::ConnectAPI::App.find(app_identifier) ||
                CrRelease.fail!("No App Store Connect app for #{app_identifier}")
      Version.equivalent_builds(build_number).find do |candidate|
        Spaceship::ConnectAPI::Build.all(app_id: asc_app.id, version: version, build_number: candidate).any?
      end
    end
  end
end
