module DaikinMatter
  class Bridge < Matter::Device
    AGGREGATOR_ENDPOINT = 1_u16
    VENDOR_NAME         = "Daikin"
    PRODUCT_NAME        = "Daikin Air Conditioner"

    # Bump when a release changes the air conditioner template's device types,
    # clusters, features or fixed attributes, so controllers read the bridge again
    STRUCTURE_REVISION = 1

    private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
    private record Identity, discriminator : UInt16, pin : UInt32, unique_id : String

    endpoint AGGREGATOR_ENDPOINT, device_type: Matter::DeviceType::AGGREGATOR

    # A unit is a thermostat with the fan control a room air conditioner has
    endpoint_template :air_conditioner,
      device_type: [Matter::DeviceType::THERMOSTAT, Matter::DeviceType::BRIDGED_NODE],
      parameters: {name: String, unique_id: String, swing: String} do
      cluster AirConditioner
      cluster Fan, swing: Swing.parse(swing)
      cluster Matter::Cluster::Identify
      cluster Matter::Cluster::Groups
      cluster Info, vendor_name: VENDOR_NAME, product_name: PRODUCT_NAME, node_label: name,
        unique_id: unique_id, reachable: false
    end

    getter units = [] of Unit

    @identity : Identity
    @bridge_storage : Matter::Storage::Backend
    @poll_interval : Time::Span
    @stop_polling = Channel(Nil).new
    @poll_workers = [] of Channel(Nil)
    @shutdown_started = Atomic(Bool).new(false)

    def initialize(config : Config, storage : Matter::Storage::Backend,
                   *, port : Int32 = DEFAULT_PORT, ip_addresses : Array(Socket::IPAddress)? = nil,
                   poll_interval : Time::Span? = nil)
      storage.open
      @bridge_storage = storage
      @identity = load_identity(storage)
      @poll_interval = poll_interval || config.poll_interval.seconds
      super(storage, ip_addresses: ip_addresses, port: port)
      configure_units(config.air_conditioners)
    end

    def device_name : String
      "Daikin Matter Bridge"
    end

    def primary_device_type_id : UInt32
      Matter::DeviceType::ROOT_NODE
    end

    def vendor_id : UInt16
      Matter::SetupPayload::TEST_VENDOR_ID_MINIMUM
    end

    def product_id : UInt16
      0xE003_u16
    end

    def software_version : UInt32
      SOFTWARE_VERSION
    end

    def software_version_string : String
      VERSION
    end

    def discriminator : UInt16
      @identity.discriminator
    end

    def setup_pin : UInt32
      @identity.pin
    end

    def unique_id : String
      @identity.unique_id
    end

    def running? : Bool
      @started
    end

    def shutdown! : Nil
      return if @shutdown_started.swap(true)

      begin
        @stop_polling.close
        @poll_workers.each(&.receive?)
      ensure
        super
      end
    end

    protected def started_commissioning_mode : Nil
      payload = Matter::SetupPayload::QRCode.generate_qr_code(discriminator, setup_pin, vendor_id, product_id,
        capabilities: Matter::SetupPayload::QRCode::DiscoveryCapability::OnNetwork)
      puts "Matter QR payload: #{payload}"
      puts "Matter manual pairing code: #{Matter::SetupPayload.generate_manual_code(discriminator, setup_pin)}"
      STDOUT.flush
    end

    # Bumps ConfigurationVersion when the endpoints or their structure differ from
    # the last run. They're rebuilt from the configuration before the bridge
    # starts, when the library doesn't count changes itself. Returns true when it
    # bumped, a new bridge has nothing for controllers to read again.
    def record_structure : Bool
      fingerprint = "#{STRUCTURE_REVISION}:#{endpoint_ids.sort.join(',')}"
      stored = @bridge_storage.read("daikin_matter", "structure").try { |record| record["fingerprint"]?.as?(String) }
      return false if stored == fingerprint

      basic_info.increase_configuration_version if stored
      @bridge_storage.write("daikin_matter", "structure", Matter::Storage::Document{"fingerprint" => fingerprint})
      !stored.nil?
    end

    protected def on_started : Nil
      if record_structure
        Log.info { "Bridge structure changed, ConfigurationVersion is now #{basic_info.configuration_version}" }
      end
      @units.each do |unit|
        done = Channel(Nil).new
        @poll_workers << done
        spawn(name: "daikin #{unit.config.address}") do
          unit.run(@stop_polling, @poll_interval)
        ensure
          done.close
        end
      end
    end

    # The library restores endpoint templates from storage. Rebind them by
    # unit identity so edits to the order of the config keep endpoint IDs.
    private def configure_units(configs : Array(UnitConfig)) : Nil
      configured = configs.to_h { |entry| {entry.unique_id, entry} }
      endpoint_ids.each do |id|
        endpoint = node.endpoint!(id)
        next unless info = endpoint.get_cluster(Info)

        entry = configured[info.unique_id]?
        # the fan's rock support is fixed once advertised, a swing change replaces the endpoint
        if entry && endpoint.get_cluster(Fan).try(&.rock_support) == entry.swing.rock_support
          configured.delete(info.unique_id)
          bind_unit(endpoint, info, entry)
        else
          remove_endpoint(id, notify_subscribers: false)
        end
      end

      configured.each_value do |entry|
        endpoint = add_endpoint(:air_conditioner, parent_endpoint: AGGREGATOR_ENDPOINT,
          name: entry.label, unique_id: entry.unique_id, swing: entry.swing.to_s.downcase)
        bind_unit(endpoint, endpoint.get_cluster!(Info), entry)
      end
    end

    private def bind_unit(endpoint : Matter::Endpoint, info : Info, entry : UnitConfig) : Nil
      info.node_label = entry.label
      @units << Unit.new(entry, endpoint.number, endpoint.get_cluster!(AirConditioner),
        endpoint.get_cluster!(Fan), info, self)
    end

    private def load_identity(storage : Matter::Storage::Backend) : Identity
      if record = storage.read("daikin_matter", "identity")
        return Identity.new(record["discriminator"].as(Int64).to_u16, record["pin"].as(Int64).to_u32,
          record["unique_id"].as(String))
      end

      identity = Identity.new(Matter::SetupPayload.generate_random_discriminator,
        Matter::SetupPayload.generate_random_pin, Matter::SetupPayload.generate_unique_id)
      storage.write("daikin_matter", "identity", Matter::Storage::Document{
        "discriminator" => identity.discriminator.to_i64, "pin" => identity.pin.to_i64,
        "unique_id" => identity.unique_id,
      })
      identity
    end
  end
end
