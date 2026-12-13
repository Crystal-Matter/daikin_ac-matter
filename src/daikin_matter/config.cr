module DaikinMatter
  # Louvre swing the unit supports, which sets the Matter fan's rock support
  enum Swing
    None
    Vertical
    Horizontal
    Both

    def rock_support : Matter::Cluster::FanControl::RockSupport
      support = Matter::Cluster::FanControl::RockSupport::None
      support |= Matter::Cluster::FanControl::RockSupport::RockUpDown if vertical? || both?
      support |= Matter::Cluster::FanControl::RockSupport::RockLeftRight if horizontal? || both?
      support
    end
  end

  class UnitConfig
    include YAML::Serializable
    include YAML::Serializable::Strict

    MAX_NAME_BYTES = 32
    KEY_FORMAT     = /\A\d{13}\z/
    UUID_FORMAT    = /\A[0-9a-fA-F]{32}\z/

    getter host : String
    getter name : String?
    getter key : String?
    getter uuid : String?
    getter port : Int32?
    getter tls : Bool?
    getter swing : Swing = Swing::Both

    # The UUID registered with the adapter. Without a configured one it is
    # derived from the host and key, so restarts reuse the same registration.
    def registration_uuid : String?
      @uuid.try(&.delete('-').downcase) || @key.try { |key| Digest::SHA256.hexdigest("daikin_ac-matter:#{@host}:#{key}")[0, 32] }
    end

    def client : DaikinAC::Client
      DaikinAC::Client.new(@host, key: @key, uuid: registration_uuid, tls: @tls, port: @port)
    end

    def label : String
      @name || "Daikin #{@host}".byte_slice(0, MAX_NAME_BYTES)
    end

    # The adapter's address, `host` or `host:port`
    def address : String
      (port = @port) ? "#{@host}:#{port}" : @host
    end

    def unique_id : String
      Digest::SHA256.hexdigest(address)[0, 32]
    end

    # The name of the unit's outdoor temperature sensor, cut so it fits Matter's 32 bytes
    def outdoor_label : String
      suffix = " outdoor"
      base = label
      while base.bytesize + suffix.bytesize > MAX_NAME_BYTES
        base = base.rchop
      end
      "#{base.rstrip}#{suffix}"
    end

    def outdoor_unique_id : String
      Digest::SHA256.hexdigest("#{address} outdoor")[0, 32]
    end

    def validate(index : Int32) : Nil
      path = "air_conditioner[#{index}]"
      raise ArgumentError.new("#{path}.host must be nonempty") if @host.strip.empty?
      if (key = @key) && !KEY_FORMAT.matches?(key)
        raise ArgumentError.new("#{path}.key must be the 13 digit key printed on the adapter")
      end
      if (uuid = @uuid) && !UUID_FORMAT.matches?(uuid.delete('-'))
        raise ArgumentError.new("#{path}.uuid must be 32 hexadecimal digits")
      end
      if (port = @port) && !(1..65_535).includes?(port)
        raise ArgumentError.new("#{path}.port must be between 1 and 65535")
      end
      if (name = @name) && (name.strip.empty? || name.bytesize > MAX_NAME_BYTES)
        raise ArgumentError.new("#{path}.name must be nonempty and at most #{MAX_NAME_BYTES} bytes")
      end
    end
  end

  class Config
    include YAML::Serializable
    include YAML::Serializable::Strict

    POLL_INTERVAL_RANGE = 5..3600

    @[YAML::Field(key: "air_conditioner")]
    getter air_conditioners = [] of UnitConfig

    # Seconds between status polls of each unit
    getter poll_interval : Int32 = 30

    def self.parse(yaml : String) : self
      config = from_yaml(yaml)
      unless POLL_INTERVAL_RANGE.includes?(config.poll_interval)
        raise ArgumentError.new("poll_interval must be between #{POLL_INTERVAL_RANGE.begin} and #{POLL_INTERVAL_RANGE.end} seconds")
      end

      addresses = Set(String).new
      config.air_conditioners.each_with_index do |unit, index|
        unit.validate(index)
        raise ArgumentError.new("air_conditioner[#{index}].host is already configured") unless addresses.add?(unit.address)
      end
      config
    rescue error : YAML::ParseException
      raise ArgumentError.new("Invalid YAML configuration at line #{error.line_number}, column #{error.column_number}: #{error.message}")
    end
  end
end
