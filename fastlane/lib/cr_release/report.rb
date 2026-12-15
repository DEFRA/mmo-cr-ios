module CrRelease
  # Human-facing output: run warnings and the Actions step summary.
  module Report
    DATA_ESCAPES = { "%" => "%25", "\r" => "%0D", "\n" => "%0A" }.freeze
    PROPERTY_ESCAPES = DATA_ESCAPES.merge(":" => "%3A", "," => "%2C").freeze

    module_function

    def append_summary(title, rows, path: ENV["GITHUB_STEP_SUMMARY"])
      return if path.to_s.empty?

      lines = ["### #{title}", "", "| | |", "|---|---|"] + rows.map { |key, value| "| #{key} | #{value} |" }
      File.open(path, "a") { |file| file.puts(lines, "") }
    end

    # A run warning (shown on the run page) on Actions; a Fastlane warning locally.
    def warn_run(title, message, io: $stdout, actions: ENV["GITHUB_ACTIONS"] == "true")
      if actions
        io.puts("::warning title=#{escape(title, PROPERTY_ESCAPES)}::#{escape(message, DATA_ESCAPES)}")
      else
        FastlaneCore::UI.important("#{title}: #{message}")
      end
    end

    # Why a stage did not ship this run's configuration (ADR-0031).
    def skip_message(app_identifier:, build_number:, revision:, where:)
      "Build #{build_number} (config revision #{revision}) is already #{where} for #{app_identifier}. Nothing was " \
        "uploaded, so this run's CR_APP_CFG_* values were NOT applied. To ship new configuration, start a new " \
        "iOS Release run on this tag with config_revision empty."
    end

    def escape(text, escapes)
      text.to_s.gsub(Regexp.union(escapes.keys), escapes)
    end
  end
end
