require "log"
require "yaml"
require "digest/sha256"
require "matter"
require "daikin_ac"

require "./daikin_matter/config"
require "./daikin_matter/air_conditioner"
require "./daikin_matter/fan"
require "./daikin_matter/outdoor_sensor"
require "./daikin_matter/unit"
require "./daikin_matter/bridge"

module DaikinMatter
  Log = ::Log.for(self)

  VERSION = {{ `shards version "#{__DIR__}"`.chomp.stringify }}

  # Matter's SoftwareVersion: 1.4.2 is 1_004_002, so every release increases it
  SOFTWARE_VERSION = VERSION.split('.').first(3).map(&.to_u32).reduce(0_u32) { |total, part| total * 1000 + part }
end
