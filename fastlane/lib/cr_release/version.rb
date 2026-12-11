module CrRelease
  # The app version in version.properties (ADR-0031) and the TestFlight build numbers made from it.
  module Version
    PATH = File.join(ROOT, "version.properties").freeze
    # Apple: CFBundleShortVersionString is up to three period-separated integers.
    MARKETING_PATTERN = /\A\d+(?:\.\d+){0,2}\z/
    BUILD_PATTERN = /\A[1-9]\d*\z/
    MAX_REVISION = 99
    REVISION_PATTERN = /\A(?:0|[1-9]\d?)\z/

    Value = Struct.new(:marketing, :build) do
      def tag
        "v#{marketing}-BUILD_#{build}"
      end
    end

    module_function

    def read(path = PATH)
      parse(File.read(path))
    rescue Errno::ENOENT
      CrRelease.fail!("#{File.basename(path)} not found")
    end

    # xcconfig syntax: KEY = VALUE lines and // comments.
    def parse(text)
      values = text.each_line.filter_map do |line|
        line = line.sub(%r{//.*}, "").strip
        next if line.empty?

        line.split("=", 2).map(&:strip)
      end.to_h
      marketing = values["MARKETING_VERSION"].to_s
      build = values["CURRENT_PROJECT_VERSION"].to_s
      CrRelease.fail!("MARKETING_VERSION '#{marketing}' must look like 1.2.3") unless marketing.match?(MARKETING_PATTERN)
      CrRelease.fail!("CURRENT_PROJECT_VERSION '#{build}' must be a whole number from 1") unless build.match?(BUILD_PATTERN)

      Value.new(marketing, build.to_i)
    end

    # The config revision the workflow resolved for this run; local runs default to 0, CI must set it.
    def revision!(value = ENV["CONFIG_REVISION"], required: ENV["GITHUB_ACTIONS"] == "true")
      text = value.to_s.strip
      CrRelease.fail!("CONFIG_REVISION is not set; the release workflow resolves it in the validate job") if text.empty? && required
      return 0 if text.empty?
      return text.to_i if text.match?(REVISION_PATTERN)

      CrRelease.fail!("Config revision '#{value}' must be a whole number from 0 to #{MAX_REVISION}")
    end

    # Positional, so a TestFlight build reads without decoding: <build N>.<config revision R>.<0 internal | 1 external>.
    def internal_build(build, revision)
      "#{build}.#{revision}.0"
    end

    def external_build(build, revision)
      "#{build}.#{revision}.1"
    end

    # App Store Connect fills missing parts with 0 (40.1 is 40.1.0), so a lookup must try every spelling.
    def equivalent_builds(build_number)
      parts = build_number.to_s.split(".")
      parts += ["0"] * (3 - parts.length)
      parts.pop while parts.length > 1 && parts.last == "0"
      (parts.length..3).map { |length| (parts + ["0"] * (length - parts.length)).join(".") }
    end
  end
end
