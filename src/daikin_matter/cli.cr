module DaikinMatter
  module CLI
    DEFAULT_CONFIG  = "config.yaml"
    DEFAULT_STORAGE = "data/daikin_ac-matter.yml"

    private NETWORK_RETRY_INTERVAL = 1.second

    HELP = <<-TEXT
      Usage: daikin_ac-matter [--version]

      DAIKIN_CONFIG_FILE    Daikin unit configuration (default: #{DEFAULT_CONFIG})
      MATTER_STORAGE_FILE   Persistent Matter state (default: #{DEFAULT_STORAGE})
      MATTER_PORT           Matter UDP port (default: #{Matter::Device::DEFAULT_PORT})
      LOG_LEVEL             Minimum log level (default: info). The Matter library's
                            messages are shown from warn unless it's debug or trace
      TEXT

    # The Matter library logs every request at info, several lines a minute,
    # which buries the bridge's own messages. It's shown from warn, unless the
    # level is debug or trace.
    def self.configure_logging(level : ::Log::Severity, backend : ::Log::Backend, *, builder : ::Log::Builder = ::Log.builder) : Nil
      library = level <= ::Log::Severity::Debug ? level : Math.max(level, ::Log::Severity::Warn)
      ::Log.setup(builder: builder) do |config|
        config.bind("*", level, backend)
        config.bind("matter.*", library, backend)
      end
    end

    def self.run(args : Array(String) = ARGV) : Int32
      if args == ["--help"] || args == ["-h"]
        puts HELP
        return 0
      end
      if args == ["--version"]
        puts VERSION
        return 0
      end
      raise ArgumentError.new("Use --help for configuration") unless args.empty?

      configure_logging(::Log::Severity.parse(ENV["LOG_LEVEL"]? || "info"), ::Log::IOBackend.new)
      Log.info { "daikin_ac-matter #{VERSION}" }
      config_path = ENV["DAIKIN_CONFIG_FILE"]? || DEFAULT_CONFIG
      config = Config.parse(File.read(config_path))
      storage_path = ENV["MATTER_STORAGE_FILE"]? || DEFAULT_STORAGE
      port = matter_port(ENV["MATTER_PORT"]?)

      stopping = Channel(Nil).new
      Process.on_terminate { stopping.close }
      return 0 unless ip_addresses = wait_for_network(stopping)

      Dir.mkdir_p(File.dirname(storage_path), mode: 0o700)
      storage = Matter::Storage::YamlFile.new(storage_path)
      bridge = Bridge.new(config, storage, port: port, ip_addresses: ip_addresses)
      # a stuck worker never recovers in this process, exit and let Docker
      # restart it. _exit skips handlers that would wait for the stuck worker.
      bridge.on_stuck = -> do
        sleep 1.second # the error line is written asynchronously
        LibC._exit(70)
      end

      bridge.start
      return 1 unless bridge.running?

      spawn do
        stopping.receive?
        bridge.shutdown!
      end
      bridge.await_shutdown
      0
    rescue error : ArgumentError | IO::Error | Matter::Error
      STDERR.puts "daikin_ac-matter: #{error.message}"
      1
    ensure
      storage.try { |backend| backend.close if backend.open? }
    end

    private def self.wait_for_network(stopping : Channel(Nil)) : Array(Socket::IPAddress)?
      addresses = Matter::Network.local_ip_addresses_by_interface.values.flatten
      if addresses.empty?
        Log.warn { "Waiting for a usable LAN address before starting Matter" }
        while addresses.empty?
          select
          when stopping.receive?
            return
          when timeout(NETWORK_RETRY_INTERVAL)
            addresses = Matter::Network.local_ip_addresses_by_interface.values.flatten
          end
        end
      end
      Matter::Network.select_local_ip_addresses(addresses)
    end

    private def self.matter_port(value : String?) : Int32
      return Matter::Device::DEFAULT_PORT unless value

      port = value.to_i?
      raise ArgumentError.new("MATTER_PORT must be an integer between 0 and 65535") unless port && (0..65_535).includes?(port)
      port
    end
  end
end
