require "./spec_helper"
require "../src/daikin_matter/cli"

describe DaikinMatter::CLI do
  it "keeps the Matter library's request logs out at info" do
    builder = Log::Builder.new
    backend = Log::MemoryBackend.new
    DaikinMatter::CLI.configure_logging(:info, backend, builder: builder)

    builder.for("daikin_matter").info { "bridge info" }
    builder.for("matter.protocol.interaction_router").info { "ReadRequest" }
    builder.for("matter.device").warn { "Matter warning" }

    backend.entries.map(&.message).should eq(["bridge info", "Matter warning"])
  end

  it "shows everything at debug" do
    builder = Log::Builder.new
    backend = Log::MemoryBackend.new
    DaikinMatter::CLI.configure_logging(:debug, backend, builder: builder)

    builder.for("daikin_matter").debug { "poll failed" }
    builder.for("matter.protocol.interaction_router").info { "ReadRequest" }

    backend.entries.map(&.message).should eq(["poll failed", "ReadRequest"])
  end
end
