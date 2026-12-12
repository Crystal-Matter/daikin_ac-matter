require "log"
require "yaml"
require "digest/sha256"
require "matter"
require "daikin_ac"

require "./daikin_matter/config"
require "./daikin_matter/air_conditioner"
require "./daikin_matter/fan"
require "./daikin_matter/unit"
require "./daikin_matter/bridge"

module DaikinMatter
  Log = ::Log.for(self)
end
