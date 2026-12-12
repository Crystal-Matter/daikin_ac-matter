module DaikinMatter
  # The unit's fan speed and louvre swing, as a Matter fan.
  #
  # Daikin speeds map to Matter speeds 1 to 6: silence then levels 1 to 5.
  # Turning the fan off turns the unit off, a fan speed turns it back on.
  class Fan < Matter::Cluster::FanControl
    private alias Status = Matter::InteractionModel::Status

    SPEED_MAX = DaikinAC::FanRate::Level5.value.to_u8

    FAN_MODE_RATES = {
      FanMode::Low    => DaikinAC::FanRate::Level1,
      FanMode::Medium => DaikinAC::FanRate::Level3,
      FanMode::High   => DaikinAC::FanRate::Level5,
      FanMode::On     => DaikinAC::FanRate::Auto,
      FanMode::Auto   => DaikinAC::FanRate::Auto,
      FanMode::Smart  => DaikinAC::FanRate::Auto,
    }

    FORWARDED_ATTRIBUTES = {ATTR_FAN_MODE, ATTR_PERCENT_SETTING, ATTR_SPEED_SETTING, ATTR_ROCK_SETTING}

    private record Snapshot, fan_mode : FanMode, percent_setting : UInt8?, percent_current : UInt8,
      speed_setting : UInt8?, speed_current : UInt8, rock_setting : RockSupport

    @unit : Unit?

    def initialize(endpoint_id : Matter::DataType::EndpointNumber, swing : Swing)
      features = Feature::MultiSpeed | Feature::Auto
      features |= Feature::Rocking unless swing.none?
      super(endpoint_id,
        feature_map: features,
        fan_mode_sequence: FanModeSequence::OffLowMedHighAuto,
        speed_max: SPEED_MAX,
        rock_support: swing.rock_support)
    end

    def attach(unit : Unit) : Nil
      @unit = unit
    end

    # Mirrors the unit's power, fan rate and swing
    def report(control : DaikinAC::ControlInfo) : Nil
      self.rock_setting = rock_setting_for(control.fan_direction) if feature_map.rocking?

      unless control.power?
        report_speed(SPEED_OFF, FanMode::Off)
        return
      end

      rate = control.fan_rate
      if rate.auto?
        self.fan_mode = FanMode::Auto
        self.percent_setting = nil
        self.speed_setting = nil
      else
        speed = rate.value.to_u8
        report_speed(speed, mode_for(speed))
      end
    end

    def step(request : StepRequest) : Status
      snapshot = take_snapshot
      status = super
      return status unless status.success?

      commit(snapshot) { |rollback| speed_change(rollback, speed_setting || SPEED_OFF) }
    end

    protected def handle_write_attribute(attribute_id : UInt32, value : TLV::Any) : Status
      return super unless FORWARDED_ATTRIBUTES.includes?(attribute_id)

      snapshot = take_snapshot
      status = super
      return status unless status.success?

      commit(snapshot) do |rollback|
        case attribute_id
        when ATTR_ROCK_SETTING
          Unit::Change.new(rollback, fan_direction: direction_for(rock_setting))
        when ATTR_FAN_MODE
          rate = FAN_MODE_RATES[fan_mode]?
          rate ? Unit::Change.new(rollback, power: true, fan_rate: rate) : Unit::Change.new(rollback, power: false)
        else
          speed_change(rollback, speed_setting || SPEED_OFF)
        end
      end
    end

    private def speed_change(rollback : Proc(Nil), speed : UInt8) : Unit::Change?
      return Unit::Change.new(rollback, power: false) if speed == SPEED_OFF
      rate = DaikinAC::FanRate.from_value?(speed.to_i) || return
      Unit::Change.new(rollback, power: true, fan_rate: rate)
    end

    private def report_speed(speed : UInt8, mode : FanMode) : Nil
      percent = (speed.to_f / SPEED_MAX * PERCENT_MAX).round.to_u8
      self.fan_mode = mode
      self.speed_setting = speed
      self.speed_current = speed
      self.percent_setting = percent
      self.percent_current = percent
    end

    private def mode_for(speed : UInt8) : FanMode
      case speed
      when .<= DaikinAC::FanRate::Level1.value then FanMode::Low
      when .<= DaikinAC::FanRate::Level3.value then FanMode::Medium
      else                                          FanMode::High
      end
    end

    private def rock_setting_for(direction : DaikinAC::FanDirection) : RockSupport
      setting = RockSupport::None
      setting |= RockSupport::RockUpDown if direction.vertical? || direction.both?
      setting |= RockSupport::RockLeftRight if direction.horizontal? || direction.both?
      setting & rock_support
    end

    private def direction_for(setting : RockSupport) : DaikinAC::FanDirection
      vertical = setting.rock_up_down?
      horizontal = setting.rock_left_right?
      if vertical && horizontal
        DaikinAC::FanDirection::Both
      elsif vertical
        DaikinAC::FanDirection::Vertical
      elsif horizontal
        DaikinAC::FanDirection::Horizontal
      else
        DaikinAC::FanDirection::Stop
      end
    end

    private def commit(snapshot : Snapshot, & : Proc(Nil) -> Unit::Change?) : Status
      rollback = -> { restore(snapshot) }
      change = yield rollback
      return Status.success if change && (unit = @unit) && unit.enqueue(change)

      restore(snapshot)
      Status.failure
    end

    private def restore(snapshot : Snapshot) : Nil
      self.fan_mode = snapshot.fan_mode
      self.percent_setting = snapshot.percent_setting
      self.percent_current = snapshot.percent_current
      self.speed_setting = snapshot.speed_setting
      self.speed_current = snapshot.speed_current
      self.rock_setting = snapshot.rock_setting
    end

    private def take_snapshot : Snapshot
      Snapshot.new(fan_mode, percent_setting, percent_current, speed_setting, speed_current, rock_setting)
    end
  end
end
