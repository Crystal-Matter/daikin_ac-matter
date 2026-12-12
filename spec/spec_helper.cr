require "spec"
require "log/spec"
require "../src/daikin_matter"
require "./support/daikin_fixture"

alias Info = Matter::Cluster::BridgedDeviceBasicInformation
alias Status = Matter::InteractionModel::Status
alias SystemMode = Matter::Cluster::Thermostat::SystemMode
alias FanMode = Matter::Cluster::FanControl::FanMode
alias RockSupport = Matter::Cluster::FanControl::RockSupport

def unit_entry(fixture : DaikinFixture, name : String = "Lounge", **options)
  {host: "127.0.0.1", port: fixture.port, tls: false, name: name}.merge(options)
end

def config_for(*units) : DaikinMatter::Config
  DaikinMatter::Config.parse({air_conditioner: units.to_a}.to_json)
end

def bridge_for(config : DaikinMatter::Config, storage : Matter::Storage::Backend = Matter::Storage::Memory.new) : DaikinMatter::Bridge
  DaikinMatter::Bridge.new(config, storage, port: 0, ip_addresses: [Socket::IPAddress.new("127.0.0.1", 0)])
end
