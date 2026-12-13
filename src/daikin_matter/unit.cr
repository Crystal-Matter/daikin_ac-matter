module DaikinMatter
  # One air conditioner: polls the unit and applies Matter changes to it.
  #
  # Matter dispatches writes while holding the node's protocol lock, so a write
  # never waits on the unit. It is applied to the clusters, acknowledged and
  # queued; the unit's worker fiber applies queued changes and polls in order,
  # and publishes the results under the protocol lock. A change the unit
  # rejects is rolled back.
  class Unit
    private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
    private alias Failure = DaikinAC::Error | IO::Error | OpenSSL::Error | ArgumentError

    # Consecutive failed polls before the unit is reported unreachable
    UNREACHABLE_AFTER = 3

    # Changes waiting for the unit, further writes are refused
    QUEUE_SIZE = 16

    # A change to the unit's settings, with how to undo it in the clusters
    record Change,
      rollback : Proc(Nil),
      power : Bool? = nil,
      mode : DaikinAC::Mode? = nil,
      target_temperature : Float64? = nil,
      fan_rate : DaikinAC::FanRate? = nil,
      fan_direction : DaikinAC::FanDirection? = nil,
      auto_temperature : Float64? = nil

    getter config : UnitConfig
    getter endpoint_number : UInt16
    # the outdoor temperature sensor, added once the unit reports an outdoor temperature
    property outdoor : OutdoorSensor?

    @changes = Channel(Change).new(QUEUE_SIZE)
    @pending = Atomic(Int32).new(0)
    @failed_polls = 0
    @last_failure : String?

    def initialize(@config : UnitConfig, @endpoint_number : UInt16, @thermostat : AirConditioner,
                   @fan : Fan, @info : Info, @device : Bridge, @client : DaikinAC::Client = config.client)
      @thermostat.attach(self)
      @fan.attach(self)
      self.reachable = false
      Log.info { "Configured Daikin unit #{description}" }
    end

    # Queues a change, returning `false` when the queue is full
    def enqueue(change : Change) : Bool
      @pending.add(1)
      select
      when @changes.send(change)
        true
      else
        @pending.sub(1)
        Log.warn { "Daikin unit #{description} has too many changes waiting, refusing another" }
        false
      end
    end

    # Applies queued changes and polls every *interval* until *stop* closes
    def run(stop : Channel(Nil), interval : Time::Span) : Nil
      next_poll = Time.instant
      loop do
        select
        when stop.receive?
          break
        when change = @changes.receive
          apply(change)
        when timeout({next_poll - Time.instant, Time::Span.zero}.max)
          refresh
          next_poll = Time.instant + interval
        end
      end
    end

    # Applies every queued change now
    def apply_pending : Nil
      loop do
        select
        when change = @changes.receive
          apply(change)
        else
          break
        end
      end
    end

    # Reads the unit's settings and its indoor and outdoor temperatures
    def refresh : Nil
      control = @client.control_info
      sensors = @client.sensor_info
      @device.with_protocol_lock do
        # a queued change would be undone by reporting the settings it replaces
        report(control) if @pending.get.zero?
        @thermostat.report_temperature(sensors.inside_temperature)
        report_outdoor(sensors.outside_temperature)
      end
      @failed_polls = 0
    rescue error : Failure
      @failed_polls += 1
      message = failure_message(error)
      if @failed_polls >= UNREACHABLE_AFTER && @info.reachable?
        @device.with_protocol_lock { self.reachable = false }
        Log.warn { "Daikin unit #{description} is unreachable after #{@failed_polls} failed polls. #{message}" }
      else
        Log.debug { "Daikin unit #{description} status poll failed. #{message}" }
      end
    end

    def description : String
      "#{@config.label.inspect} at #{@config.address} (Matter endpoint #{@endpoint_number})"
    end

    # The adapter needs every setting on each write so the current ones are read first
    private def apply(change : Change) : Nil
      current = @client.control_info
      params = DaikinAC::Client.control_params(current, change.power, change.mode,
        target_temperature(current, change), nil, change.fan_rate, change.fan_direction)
      @client.request("/aircon/set_control_info", params)
      Log.info { "Daikin unit #{description} set #{params.join(", ") { |key, value| "#{key}=#{value}" }}" }

      @device.with_protocol_lock do
        @pending.sub(1)
        report(DaikinAC::ControlInfo.new(DaikinAC::Response.new(current.raw.values.merge(params))))
      end
    rescue error : Failure
      message = failure_message(error)
      @device.with_protocol_lock do
        @pending.sub(1)
        change.rollback.call
        self.reachable = false
      end
      Log.warn { "Daikin unit #{description} rejected a change. #{message}" } if message != @last_failure
      @last_failure = message
    end

    # Some units remember an offset rather than a temperature for auto mode,
    # those are given the Matter set point when switching to it
    private def target_temperature(current : DaikinAC::ControlInfo, change : Change) : Float64?
      return change.target_temperature if change.target_temperature
      return unless (mode = change.mode) && mode.auto? && current.mode != mode

      remembered = current.remembered_temperature(DaikinAC::Mode::Auto).try(&.to_f?)
      change.auto_temperature if remembered.nil? || remembered < AirConditioner::MIN_ABSOLUTE_SETPOINT
    end

    private def report(control : DaikinAC::ControlInfo) : Nil
      @thermostat.report(control)
      @fan.report(control)
      self.reachable = true
      @last_failure = nil
    end

    # The outdoor sensor is added the first time the unit gives a reading, a unit
    # without an outdoor sensor never gets one
    private def report_outdoor(celsius : Float64?) : Nil
      sensor = @outdoor
      if sensor.nil? && celsius
        sensor = @device.add_outdoor_sensor(self)
        sensor.info.reachable = @info.reachable?
      end
      sensor.try &.report(celsius)
    end

    private def reachable=(reachable : Bool) : Nil
      @info.reachable = reachable
      @outdoor.try &.info.reachable = reachable
    end

    private def failure_message(error : Exception) : String
      if (io_error = error.as?(IO::Error)) && (os_error = io_error.os_error)
        return os_error.message
      end
      error.message || error.class.name
    end
  end
end
