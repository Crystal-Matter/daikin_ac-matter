require "./spec_helper"

describe DaikinMatter::Config do
  it "parses units with defaults" do
    config = DaikinMatter::Config.parse(<<-YAML)
      air_conditioner:
        - host: "192.0.2.20"
          key: "0123456789012"
          name: "Lounge"
        - host: "192.0.2.21"
          swing: vertical
      YAML

    config.poll_interval.should eq(30)
    first, second = config.air_conditioners
    first.label.should eq("Lounge")
    first.swing.should eq(DaikinMatter::Swing::Both)
    first.client.tls?.should be_true
    second.label.should eq("Daikin 192.0.2.21")
    second.swing.should eq(DaikinMatter::Swing::Vertical)
    second.client.tls?.should be_false
    second.registration_uuid.should be_nil
  end

  it "derives a stable registration uuid from the host and key" do
    yaml = %(air_conditioner: [{host: "192.0.2.20", key: "0123456789012"}])
    uuid = DaikinMatter::Config.parse(yaml).air_conditioners.first.registration_uuid
    uuid.should match(/\A[0-9a-f]{32}\z/)
    DaikinMatter::Config.parse(yaml).air_conditioners.first.client.uuid.should eq(uuid)

    configured = %(air_conditioner: [{host: "192.0.2.20", key: "0123456789012", uuid: "7B9C9A47-C9C6-4EE1-9063-848E67CC7EDD"}])
    DaikinMatter::Config.parse(configured).air_conditioners.first.registration_uuid.should eq("7b9c9a47c9c64ee19063848e67cc7edd")
  end

  it "rejects invalid settings" do
    {
      %(air_conditioner: [{host: ""}])                       => /host must be nonempty/,
      %(air_conditioner: [{host: "a", key: "123"}])          => /13 digit key/,
      %(air_conditioner: [{host: "a", uuid: "xyz"}])         => /uuid must be 32/,
      %(air_conditioner: [{host: "a", port: 0}])             => /port must be between/,
      %(air_conditioner: [{host: "a", name: "#{"x" * 33}"}]) => /name must be nonempty/,
      %(air_conditioner: [{host: "a"}, {host: "a"}])         => /already configured/,
      %(poll_interval: 1)                                    => /poll_interval must be between/,
      %(air_conditioner: [{host: "a", swing: sideways}])     => /Invalid YAML/,
      %(air_conditioner: [{host: "a", colour: red}])         => /Invalid YAML/,
    }.each do |yaml, message|
      expect_raises(ArgumentError, message) { DaikinMatter::Config.parse(yaml) }
    end
  end
end
