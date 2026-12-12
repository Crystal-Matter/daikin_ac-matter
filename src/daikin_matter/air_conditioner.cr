module DaikinMatter
  # The unit's operating mode and set point, as a Matter thermostat.
  #
  # Controller writes are acknowledged once queued for the unit, a write the
  # unit then rejects is rolled back.
  #
  # Daikin units have a single set point, so both Matter set points mirror it.
  # Auto mode is advertised with a zero dead band to match.
  class AirConditioner < Matter::Cluster::Thermostat
    private alias Status = Matter::InteractionModel::Status
    private alias Celsius = Matter::Cluster::TemperatureMeasurement

    FEATURES = Feature::Heating | Feature::Cooling | Feature::Automode

    # Set point range in 0.01°C, wide enough for the heating and cooling ranges of Daikin units
    MIN_SETPOINT = 1000_i16
    MAX_SETPOINT = 3200_i16

    # Daikin remembers a per mode set point, auto mode values below this are offsets not temperatures
    MIN_ABSOLUTE_SETPOINT = 10.0

    MODES = {
      DaikinAC::Mode::Auto => SystemMode::Auto,
      DaikinAC::Mode::Cool => SystemMode::Cool,
      DaikinAC::Mode::Heat => SystemMode::Heat,
      DaikinAC::Mode::Dry  => SystemMode::Dry,
      DaikinAC::Mode::Fan  => SystemMode::FanOnly,
    }
    DAIKIN_MODES = MODES.invert

    FORWARDED_ATTRIBUTES = {ATTR_SYSTEM_MODE, ATTR_OCCUPIED_COOLING_SETPOINT, ATTR_OCCUPIED_HEATING_SETPOINT}

    private record Snapshot, mode : SystemMode, cooling : Int16, heating : Int16

    @unit : Unit?

    def initialize(endpoint_id : Matter::DataType::EndpointNumber)
      super(endpoint_id,
        feature_map: FEATURES,
        abs_min_heat_setpoint_limit: MIN_SETPOINT, abs_max_heat_setpoint_limit: MAX_SETPOINT,
        abs_min_cool_setpoint_limit: MIN_SETPOINT, abs_max_cool_setpoint_limit: MAX_SETPOINT,
        min_heat_setpoint_limit: MIN_SETPOINT, max_heat_setpoint_limit: MAX_SETPOINT,
        min_cool_setpoint_limit: MIN_SETPOINT, max_cool_setpoint_limit: MAX_SETPOINT,
        min_setpoint_dead_band: 0_i8,
        control_sequence_of_operation: ControlSequenceOfOperation::CoolingAndHeating)
    end

    def attach(unit : Unit) : Nil
      @unit = unit
    end

    # Mirrors the unit's power, mode and set point
    def report(control : DaikinAC::ControlInfo) : Nil
      self.mode = control.power? ? MODES[control.mode] : SystemMode::Off
      return unless celsius = control.target_temperature
      return if celsius < MIN_ABSOLUTE_SETPOINT

      setpoint = Celsius.from_celsius(celsius).clamp(MIN_SETPOINT, MAX_SETPOINT)
      self.occupied_heating_setpoint = setpoint
      self.occupied_cooling_setpoint = setpoint
    end

    def report_temperature(celsius : Float64?) : Nil
      update_local_temperature(celsius.try { |value| Celsius.from_celsius(value) })
    end

    def setpoint_raise_lower(request : SetpointRaiseLowerRequest) : Status
      snapshot = take_snapshot
      status = super
      return status unless status.success?

      written = request.mode.heat? ? ATTR_OCCUPIED_HEATING_SETPOINT : ATTR_OCCUPIED_COOLING_SETPOINT
      commit(snapshot) { |rollback| Unit::Change.new(rollback, target_temperature: target_celsius(written)) }
    end

    protected def handle_write_attribute(attribute_id : UInt32, value : TLV::Any) : Status
      return super unless FORWARDED_ATTRIBUTES.includes?(attribute_id)

      snapshot = take_snapshot
      status = super
      return status unless status.success?

      if attribute_id == ATTR_SYSTEM_MODE
        commit(snapshot) { |rollback| mode_change(rollback) }
      else
        commit(snapshot) { |rollback| Unit::Change.new(rollback, target_temperature: target_celsius(attribute_id)) }
      end
    end

    private def mode_change(rollback : Proc(Nil)) : Unit::Change?
      return Unit::Change.new(rollback, power: false) if system_mode.off?

      mode = DAIKIN_MODES[system_mode]? || return
      # switching modes uses the set point the unit remembers for the new mode,
      # auto mode on some units remembers an offset so is given a temperature
      Unit::Change.new(rollback, power: true, mode: mode, auto_temperature: Celsius.to_celsius(occupied_cooling_setpoint))
    end

    # The set point to send: the one for the active mode, otherwise the one written
    private def target_celsius(written : UInt32) : Float64
      setpoint = case system_mode
                 when .heat? then occupied_heating_setpoint
                 when .cool? then occupied_cooling_setpoint
                 else
                   written == ATTR_OCCUPIED_HEATING_SETPOINT ? occupied_heating_setpoint : occupied_cooling_setpoint
                 end
      Celsius.to_celsius(setpoint)
    end

    private def commit(snapshot : Snapshot, & : Proc(Nil) -> Unit::Change?) : Status
      rollback = -> { restore(snapshot) }
      change = yield rollback
      return Status.success if change && (unit = @unit) && unit.enqueue(change)

      restore(snapshot)
      Status.failure
    end

    private def restore(snapshot : Snapshot) : Nil
      self.mode = snapshot.mode
      self.occupied_heating_setpoint = snapshot.heating
      self.occupied_cooling_setpoint = snapshot.cooling
    end

    private def take_snapshot : Snapshot
      Snapshot.new(system_mode, occupied_cooling_setpoint, occupied_heating_setpoint)
    end
  end
end
