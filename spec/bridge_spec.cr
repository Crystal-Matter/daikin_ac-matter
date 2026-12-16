require "./spec_helper"

# Writes like a controller would, then lets the units apply the queued changes
private def write(bridge : DaikinMatter::Bridge, cluster : Matter::Cluster::Base, attribute : UInt32, value) : Status
  status = cluster.write_attribute(attribute, TLV::Any.new(value))
  bridge.units.each(&.apply_pending)
  status
end

# A client whose requests fail the way HTTP::Client fails on a garbled reply:
# with a plain Exception rather than an IO::Error
class BrokenReplyClient < DaikinAC::Client
  property? broken = true
  # how long each request takes, to leave a unit's worker on one step
  property delay : Time::Span? = nil

  def request(path : String, params : Hash(String, String)? = nil, *, retry_auth : Bool = true) : DaikinAC::Response
    delay.try { |span| sleep span }
    raise "Invalid HTTP response" if broken?
    super
  end
end

describe DaikinMatter::Bridge do
  it "bridges each unit as a thermostat with fan control" do
    first = DaikinFixture.new
    second = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(first), unit_entry(second, "Bedroom", swing: "none")))

    aggregator = bridge.node.endpoint!(1_u16)
    aggregator.device_types.map(&.device_type_id.id).should eq([Matter::DeviceType::AGGREGATOR])
    aggregator.descriptor.parts_list.should eq([2_u16, 3_u16])

    endpoint = bridge.node.endpoint!(2_u16)
    endpoint.parent_endpoint_id.should eq(1_u16)
    endpoint.device_types.map(&.device_type_id.id).should eq([Matter::DeviceType::THERMOSTAT, Matter::DeviceType::BRIDGED_NODE])
    endpoint.get_cluster!(Info).node_label.should eq("Lounge")
    endpoint.get_cluster!(Info).reachable?.should be_false
    endpoint.get_cluster!(DaikinMatter::Fan).rock_support.should eq(RockSupport::RockUpDown | RockSupport::RockLeftRight)

    bedroom_fan = bridge.node.endpoint!(3_u16).get_cluster!(DaikinMatter::Fan)
    bedroom_fan.feature_map.rocking?.should be_false
  ensure
    bridge.try &.shutdown!
    first.try &.close
    second.try &.close
  end

  it "mirrors the unit's state when polled" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    endpoint = bridge.node.endpoint!(2_u16)
    thermostat = endpoint.get_cluster!(DaikinMatter::AirConditioner)
    fan = endpoint.get_cluster!(DaikinMatter::Fan)

    bridge.units.first.refresh
    endpoint.get_cluster!(Info).reachable?.should be_true
    thermostat.system_mode.should eq(SystemMode::Cool)
    thermostat.occupied_cooling_setpoint.should eq(1800)
    thermostat.occupied_heating_setpoint.should eq(1800)
    thermostat.local_temperature.should eq(2400)
    fan.fan_mode.should eq(FanMode::Low)
    fan.speed_current.should eq(1)
    fan.rock_setting.should eq(RockSupport::None)

    fixture.control.merge!({"pow" => "0", "f_rate" => "A", "f_dir" => "3"})
    fixture.inside_temperature = "26.5"
    bridge.units.first.refresh
    thermostat.system_mode.should eq(SystemMode::Off)
    thermostat.local_temperature.should eq(2650)
    fan.fan_mode.should eq(FanMode::Off)
    fan.rock_setting.should eq(RockSupport::RockUpDown | RockSupport::RockLeftRight)

    fixture.control["pow"] = "1"
    bridge.units.first.refresh
    fan.fan_mode.should eq(FanMode::Auto)
    fan.percent_setting.should be_nil
    fixture.writes.should be_empty
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "applies thermostat writes to the unit" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    thermostat = bridge.node.endpoint!(2_u16).get_cluster!(DaikinMatter::AirConditioner)
    bridge.units.first.refresh

    write(bridge, thermostat, DaikinMatter::AirConditioner::ATTR_OCCUPIED_COOLING_SETPOINT, 2250_i16).should eq(Status.success)
    fixture.control["stemp"].should eq("22.5")
    thermostat.occupied_heating_setpoint.should eq(2250)

    # switching mode uses the set point the unit remembers for it
    write(bridge, thermostat, DaikinMatter::AirConditioner::ATTR_SYSTEM_MODE, SystemMode::Heat.value).should eq(Status.success)
    fixture.control.values_at("pow", "mode", "stemp").should eq({"1", "4", "25.0"})
    thermostat.occupied_heating_setpoint.should eq(2500)
    thermostat.occupied_cooling_setpoint.should eq(2500)

    request = Matter::Cluster::Thermostat::SetpointRaiseLowerRequest.new(:heat, -10_i8)
    thermostat.setpoint_raise_lower(request).should eq(Status.success)
    bridge.units.first.apply_pending
    fixture.control["stemp"].should eq("24.0")

    write(bridge, thermostat, DaikinMatter::AirConditioner::ATTR_SYSTEM_MODE, SystemMode::Off.value).should eq(Status.success)
    fixture.control.values_at("pow", "mode").should eq({"0", "4"})

    write(bridge, thermostat, DaikinMatter::AirConditioner::ATTR_SYSTEM_MODE, SystemMode::Dry.value).should eq(Status.success)
    fixture.control.values_at("pow", "mode", "stemp", "shum").should eq({"1", "2", "M", "50"})
    thermostat.occupied_cooling_setpoint.should eq(2400)
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "gives auto mode a set point when the unit remembers an offset" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    thermostat = bridge.node.endpoint!(2_u16).get_cluster!(DaikinMatter::AirConditioner)
    bridge.units.first.refresh

    write(bridge, thermostat, DaikinMatter::AirConditioner::ATTR_SYSTEM_MODE, SystemMode::Auto.value).should eq(Status.success)
    fixture.control.values_at("mode", "stemp").should eq({"0", "18.0"})
    thermostat.system_mode.should eq(SystemMode::Auto)
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "applies fan writes to the unit" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    endpoint = bridge.node.endpoint!(2_u16)
    fan = endpoint.get_cluster!(DaikinMatter::Fan)
    thermostat = endpoint.get_cluster!(DaikinMatter::AirConditioner)
    bridge.units.first.refresh

    write(bridge, fan, DaikinMatter::Fan::ATTR_SPEED_SETTING, 4_u8).should eq(Status.success)
    fixture.control["f_rate"].should eq("5")
    fan.fan_mode.should eq(FanMode::Medium)

    write(bridge, fan, DaikinMatter::Fan::ATTR_FAN_MODE, FanMode::Auto.value).should eq(Status.success)
    fixture.control["f_rate"].should eq("A")

    write(bridge, fan, DaikinMatter::Fan::ATTR_PERCENT_SETTING, 100_u8).should eq(Status.success)
    fixture.control["f_rate"].should eq("7")

    write(bridge, fan, DaikinMatter::Fan::ATTR_ROCK_SETTING, RockSupport::RockUpDown.value).should eq(Status.success)
    fixture.control["f_dir"].should eq("1")

    # the fan turns the unit off and back on
    write(bridge, fan, DaikinMatter::Fan::ATTR_FAN_MODE, FanMode::Off.value).should eq(Status.success)
    fixture.control["pow"].should eq("0")
    thermostat.system_mode.should eq(SystemMode::Off)

    step = Matter::Cluster::FanControl::StepRequest.new(:increase)
    fan.step(step).should eq(Status.success)
    bridge.units.first.apply_pending
    fixture.control.values_at("pow", "mode", "f_rate").should eq({"1", "3", "B"})
    thermostat.system_mode.should eq(SystemMode::Cool)
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "rolls back writes the unit rejects" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    endpoint = bridge.node.endpoint!(2_u16)
    thermostat = endpoint.get_cluster!(DaikinMatter::AirConditioner)
    fan = endpoint.get_cluster!(DaikinMatter::Fan)
    info = endpoint.get_cluster!(Info)
    unit = bridge.units.first
    unit.refresh

    fixture.reject_writes = true
    Log.capture("daikin_matter") do |logs|
      # acknowledged once queued, then undone when the unit refuses it
      thermostat.write_attribute(DaikinMatter::AirConditioner::ATTR_SYSTEM_MODE, TLV::Any.new(SystemMode::Heat.value)).should eq(Status.success)
      thermostat.system_mode.should eq(SystemMode::Heat)
      unit.apply_pending
      logs.check(:warn, /"Lounge" at 127\.0\.0\.1:\d+ \(Matter endpoint 2\) rejected a change\. .*PARAM NG/)
    end
    thermostat.system_mode.should eq(SystemMode::Cool)
    info.reachable?.should be_false

    write(bridge, thermostat, DaikinMatter::AirConditioner::ATTR_OCCUPIED_COOLING_SETPOINT, 2600_i16)
    thermostat.occupied_cooling_setpoint.should eq(1800)
    thermostat.occupied_heating_setpoint.should eq(1800)

    write(bridge, fan, DaikinMatter::Fan::ATTR_SPEED_SETTING, 6_u8)
    fan.speed_setting.should eq(1)
    fan.fan_mode.should eq(FanMode::Low)
    fixture.writes.should be_empty

    fixture.reject_writes = false
    unit.refresh
    info.reachable?.should be_true
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "keeps queued changes through a poll and refuses writes when the queue is full" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    thermostat = bridge.node.endpoint!(2_u16).get_cluster!(DaikinMatter::AirConditioner)
    unit = bridge.units.first
    unit.refresh

    attribute = DaikinMatter::AirConditioner::ATTR_OCCUPIED_COOLING_SETPOINT
    thermostat.write_attribute(attribute, TLV::Any.new(2000_i16)).should eq(Status.success)
    unit.refresh
    thermostat.occupied_cooling_setpoint.should eq(2000)

    (DaikinMatter::Unit::QUEUE_SIZE - 1).times { |index| thermostat.write_attribute(attribute, TLV::Any.new(2100_i16 + index)) }
    thermostat.write_attribute(attribute, TLV::Any.new(2500_i16)).should eq(Status.failure)
    thermostat.occupied_cooling_setpoint.should eq(2100 + DaikinMatter::Unit::QUEUE_SIZE - 2)

    unit.apply_pending
    fixture.writes.size.should eq(DaikinMatter::Unit::QUEUE_SIZE)
    fixture.control["stemp"].should eq("21.0") # 21.14°C to the nearest 0.5
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "warns about a unit that doesn't answer from the start" do
    fixture = DaikinFixture.new
    fixture.offline = true
    bridge = bridge_for(config_for(unit_entry(fixture)))
    unit = bridge.units.first
    Log.capture("daikin_matter") do |logs|
      (DaikinMatter::Unit::UNREACHABLE_AFTER * 2).times { unit.refresh }
      logs.check(:warn, /"Lounge" .* is unreachable after 3 failed polls/)
      logs.check(:info, /reconnecting with a new client/)
      # once per outage
      expect_raises(Spec::AssertionFailed) { logs.check(:warn, /is unreachable/) }
    end
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "keeps a unit reachable until several polls fail" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    info = bridge.node.endpoint!(2_u16).get_cluster!(Info)
    unit = bridge.units.first
    unit.refresh

    fixture.offline = true
    (DaikinMatter::Unit::UNREACHABLE_AFTER - 1).times { unit.refresh }
    info.reachable?.should be_true
    unit.refresh
    info.reachable?.should be_false

    fixture.offline = false
    unit.refresh
    info.reachable?.should be_true
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "bridges the outdoor temperature as its own sensor once the unit reports one" do
    fixture = DaikinFixture.new
    fixture.outside_temperature = "-"
    bridge = bridge_for(config_for(unit_entry(fixture)))
    unit = bridge.units.first

    # a unit without an outdoor reading has no sensor
    unit.refresh
    unit.outdoor.should be_nil
    bridge.endpoint_ids.should eq([1_u16, 2_u16])

    fixture.outside_temperature = "31.5"
    Log.capture("daikin_matter") do |logs|
      unit.refresh
      logs.check(:info, /reports an outdoor temperature, bridging it as "Lounge outdoor" on Matter endpoint 3/)
    end
    sensor = unit.outdoor || fail "no outdoor sensor"
    sensor.endpoint_number.should eq(3_u16)
    endpoint = bridge.node.endpoint!(3_u16)
    endpoint.parent_endpoint_id.should eq(1_u16)
    endpoint.device_types.map(&.device_type_id.id).should eq([Matter::DeviceType::TEMPERATURE_SENSOR, Matter::DeviceType::BRIDGED_NODE])
    bridge.node.endpoint!(1_u16).descriptor.parts_list.should eq([2_u16, 3_u16])
    info = endpoint.get_cluster!(Info)
    info.node_label.should eq("Lounge outdoor")
    info.product_name.should eq("Daikin Outdoor Unit")
    info.reachable?.should be_true
    endpoint.get_cluster!(Matter::Cluster::TemperatureMeasurement).measured_value.should eq(3150)

    # one sensor, updated on each poll
    fixture.outside_temperature = "29.0"
    unit.refresh
    bridge.endpoint_ids.should eq([1_u16, 2_u16, 3_u16])
    sensor.measurement.measured_value.should eq(2900)

    # it follows the unit's reachability
    fixture.offline = true
    DaikinMatter::Unit::UNREACHABLE_AFTER.times { unit.refresh }
    info.reachable?.should be_false
    fixture.offline = false
    unit.refresh
    info.reachable?.should be_true
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "keeps the last outdoor reading through gaps, then clears it" do
    measurement = Matter::Cluster::TemperatureMeasurement.new(Matter::DataType::EndpointNumber.new(3_u16),
      min_measured_value: DaikinMatter::OutdoorSensor::MIN_TEMPERATURE, max_measured_value: DaikinMatter::OutdoorSensor::MAX_TEMPERATURE)
    info = Info.new(Matter::DataType::EndpointNumber.new(3_u16), unique_id: "outdoor")
    sensor = DaikinMatter::OutdoorSensor.new(3_u16, measurement, info)
    now = Time.instant

    sensor.report(nil, now)
    measurement.measured_value.should be_nil
    sensor.report(12.0, now)
    sensor.report(nil, now + 59.minutes)
    measurement.measured_value.should eq(1200)
    sensor.report(nil, now + 61.minutes)
    measurement.measured_value.should be_nil
    sensor.report(-80.0, now + 62.minutes)
    measurement.measured_value.should eq(DaikinMatter::OutdoorSensor::MIN_TEMPERATURE)
  end

  it "keeps outdoor sensors across restarts and drops them with their unit" do
    first = DaikinFixture.new
    second = DaikinFixture.new
    storage = Matter::Storage::Memory.new
    lounge = unit_entry(first)
    bedroom = unit_entry(second, "A rather long bedroom name here")

    bridge = bridge_for(config_for(lounge, bedroom), storage)
    bridge.units.each(&.refresh)
    bridge.units.map { |unit| unit.outdoor.try(&.endpoint_number) }.should eq([4_u16, 5_u16])
    bridge.node.endpoint!(5_u16).get_cluster!(Info).node_label.should eq("A rather long bedroom na outdoor")
    bridge.record_structure.should be_false
    bridge.shutdown!

    # restored before the unit reports again, without a ConfigurationVersion bump
    first.outside_temperature = "-"
    bridge = bridge_for(config_for(lounge, bedroom), storage)
    bridge.record_structure.should be_false
    bridge.units.map { |unit| unit.outdoor.try(&.endpoint_number) }.should eq([4_u16, 5_u16])
    # unreachable with their unit until it answers
    bridge.node.endpoint!(4_u16).get_cluster!(Info).reachable?.should be_false
    bridge.units.first.refresh
    bridge.node.endpoint!(4_u16).get_cluster!(Info).reachable?.should be_true
    bridge.endpoint_ids.should eq([1_u16, 2_u16, 3_u16, 4_u16, 5_u16])
    bridge.shutdown!

    bridge = bridge_for(config_for(bedroom), storage)
    bridge.endpoint_ids.should eq([1_u16, 3_u16, 5_u16])
    bridge.units.first.outdoor.try(&.endpoint_number).should eq(5_u16)
  ensure
    bridge.try &.shutdown!
    first.try &.close
    second.try &.close
  end

  it "replaces a unit's client after repeated failures, whatever the error" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    endpoint = bridge.node.endpoint!(2_u16)
    info = endpoint.get_cluster!(Info)
    unit = DaikinMatter::Unit.new(bridge.units.first.config, 2_u16, endpoint.get_cluster!(DaikinMatter::AirConditioner),
      endpoint.get_cluster!(DaikinMatter::Fan), info, bridge, BrokenReplyClient.new("127.0.0.1", tls: false, port: fixture.port))
    bridge.units.first.refresh
    info.reachable?.should be_true

    Log.capture("daikin_matter") do |logs|
      (DaikinMatter::Unit::UNREACHABLE_AFTER - 1).times { unit.refresh }
      logs.check(:error, /"Lounge" at 127\.0\.0\.1:\d+ \(Matter endpoint 2\) had an unexpected error/)
      info.reachable?.should be_true

      unit.refresh
      info.reachable?.should be_false
      logs.check(:warn, /is unreachable after 3 failed polls\. Invalid HTTP response/)
      logs.check(:info, /still isn't answering, reconnecting with a new client/)

      # the new client answers, the way a restart did
      unit.refresh
      info.reachable?.should be_true
      logs.check(:info, /"Lounge" .* is reachable again/)
    end
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "reports a unit stuck on one step" do
    fixture = DaikinFixture.new
    bridge = bridge_for(config_for(unit_entry(fixture)))
    endpoint = bridge.node.endpoint!(2_u16)
    client = BrokenReplyClient.new("127.0.0.1", tls: false, port: fixture.port)
    client.broken = false
    client.delay = 200.milliseconds
    unit = DaikinMatter::Unit.new(bridge.units.first.config, 2_u16, endpoint.get_cluster!(DaikinMatter::AirConditioner),
      endpoint.get_cluster!(DaikinMatter::Fan), endpoint.get_cluster!(Info), bridge, client)
    bridge.units.clear
    bridge.units << unit
    stuck = 0
    bridge.on_stuck = -> { stuck += 1; nil }

    bridge.check_workers.should be_false
    spawn { unit.refresh }
    Fiber.yield
    bridge.check_workers.should be_false
    Log.capture("daikin_matter") do |logs|
      bridge.check_workers(Time.instant + DaikinMatter::Bridge::STUCK_AFTER + 1.second).should be_true
      logs.check(:error, /"Lounge" .* has been reading the unit's settings for 18\d seconds, restarting the bridge/)
    end
    stuck.should eq(1)
    sleep 500.milliseconds
    bridge.check_workers(Time.instant + DaikinMatter::Bridge::STUCK_AFTER + 1.second).should be_false
  ensure
    bridge.try &.shutdown!
    fixture.try &.close
  end

  it "keeps endpoint numbers across restarts and config reordering" do
    first = DaikinFixture.new
    second = DaikinFixture.new
    storage = Matter::Storage::Memory.new
    lounge = unit_entry(first)
    bedroom = unit_entry(second, "Bedroom")

    bridge = bridge_for(config_for(lounge, bedroom), storage)
    bridge.units.map { |unit| {unit.config.label, unit.endpoint_number} }.should eq([{"Lounge", 2_u16}, {"Bedroom", 3_u16}])
    bridge.shutdown!

    bridge = bridge_for(config_for(bedroom, lounge), storage)
    bridge.units.map { |unit| {unit.config.label, unit.endpoint_number} }.sort!.should eq([{"Bedroom", 3_u16}, {"Lounge", 2_u16}])
    bridge.shutdown!

    # a swing change replaces the endpoint, a removed unit is dropped
    bridge = bridge_for(config_for(bedroom.merge({swing: "vertical"})), storage)
    bridge.units.map(&.config.label).should eq(["Bedroom"])
    bridge.endpoint_ids.should eq([1_u16, bridge.units.first.endpoint_number])
    fan = bridge.node.endpoint!(bridge.units.first.endpoint_number).get_cluster!(DaikinMatter::Fan)
    fan.rock_support.should eq(RockSupport::RockUpDown)
  ensure
    bridge.try &.shutdown!
    first.try &.close
    second.try &.close
  end
end

describe "DaikinMatter versions" do
  it "reports the shard version as SoftwareVersion" do
    DaikinMatter::VERSION.should eq(YAML.parse(File.read(File.join(__DIR__, "../shard.yml")))["version"].as_s)
    bridge = bridge_for(config_for)
    bridge.software_version_string.should eq(DaikinMatter::VERSION)
    major, minor, patch = DaikinMatter::VERSION.split('.').map(&.to_u32)
    bridge.software_version.should eq(major * 1_000_000 + minor * 1000 + patch)
  ensure
    bridge.try &.shutdown!
  end

  it "bumps ConfigurationVersion when the endpoints change between runs" do
    first = DaikinFixture.new
    second = DaikinFixture.new
    storage = Matter::Storage::Memory.new

    bridge = bridge_for(config_for(unit_entry(first)), storage)
    bridge.record_structure.should be_false # a new bridge, nothing cached yet
    initial = bridge.basic_info.configuration_version
    bridge.shutdown!

    bridge = bridge_for(config_for(unit_entry(first)), storage)
    bridge.record_structure.should be_false
    bridge.basic_info.configuration_version.should eq(initial)
    bridge.shutdown!

    bridge = bridge_for(config_for(unit_entry(first), unit_entry(second, "Bedroom")), storage)
    bridge.record_structure.should be_true
    bridge.basic_info.configuration_version.should eq(initial + 1)
    bridge.shutdown!

    # the bumped version persists
    bridge = bridge_for(config_for(unit_entry(first), unit_entry(second, "Bedroom")), storage)
    bridge.record_structure.should be_false
    bridge.basic_info.configuration_version.should eq(initial + 1)
  ensure
    bridge.try &.shutdown!
    first.try &.close
    second.try &.close
  end
end
