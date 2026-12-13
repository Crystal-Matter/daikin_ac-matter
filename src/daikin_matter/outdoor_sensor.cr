module DaikinMatter
  # The temperature the unit's outdoor unit measures, bridged as its own
  # temperature sensor. Units often stop reporting it while they're off, so
  # the last reading is kept for a while rather than blanking the sensor on
  # every gap.
  class OutdoorSensor
    private alias Info = Matter::Cluster::BridgedDeviceBasicInformation
    private alias Celsius = Matter::Cluster::TemperatureMeasurement

    # What outdoor units measure, in 0.01°C
    MIN_TEMPERATURE = -5000_i16
    MAX_TEMPERATURE =  6000_i16

    # How long a reading is shown after the unit stops reporting one
    STALE_AFTER = 1.hour

    getter endpoint_number : UInt16
    getter info : Info
    getter measurement : Celsius

    @read_at : Time::Instant?

    def initialize(@endpoint_number : UInt16, @measurement : Celsius, @info : Info)
    end

    # Reports a reading, nil when the unit didn't give one. Call under the protocol lock.
    def report(celsius : Float64?, now : Time::Instant = Time.instant) : Nil
      if celsius
        @read_at = now
        @measurement.measured_value = Celsius.from_celsius(celsius).clamp(MIN_TEMPERATURE, MAX_TEMPERATURE)
      elsif (read_at = @read_at).nil? || now - read_at > STALE_AFTER
        @measurement.measured_value = nil
      end
    end
  end
end
