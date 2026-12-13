require "http/server"

# An in-process Daikin adapter that keeps its settings and applies writes
class DaikinFixture
  CONTROL_KEYS = %w[pow mode stemp shum f_rate f_dir]

  getter control = {
    "pow" => "1", "mode" => "3", "adv" => "", "stemp" => "18.0", "shum" => "0",
    "dt1" => "0", "dt2" => "M", "dt3" => "18.0", "dt4" => "25.0", "dt5" => "25.0", "dt7" => "0",
    "dh1" => "AUTO", "dh2" => "50", "dh3" => "0", "dh4" => "0", "dh5" => "0", "dh7" => "AUTO",
    "f_rate" => "B", "f_dir" => "0",
  }
  property inside_temperature = "24.0"
  # "-" when the unit has no outdoor reading
  property outside_temperature = "30.0"
  property? reject_writes = false
  property? offline = false
  getter writes = [] of Hash(String, String)
  getter port : Int32

  def initialize
    @server = HTTP::Server.new { |context| handle(context) }
    @port = @server.bind_tcp("127.0.0.1", 0).port
    spawn { @server.listen }
    Fiber.yield
  end

  def close : Nil
    @server.close
  end

  private def handle(context : HTTP::Server::Context) : Nil
    if offline?
      context.response.status_code = 503
      return
    end

    request = context.request
    body = case request.path
           when "/aircon/get_control_info" then "ret=OK," + control.join(',') { |key, value| "#{key}=#{value}" }
           when "/aircon/get_sensor_info"  then "ret=OK,htemp=#{inside_temperature},hhum=-,otemp=#{outside_temperature},err=0,cmpfreq=40"
           when "/aircon/set_control_info" then apply(request.query_params)
           else
             context.response.status_code = 404
             return
           end
    context.response.print body
  end

  private def apply(params : URI::Params) : String
    return "ret=PARAM NG" if reject_writes?

    write = CONTROL_KEYS.to_h { |key| {key, params[key]} }
    @writes << write
    @control.merge!(write)
    # the unit remembers the set point per mode
    @control["dt#{write["mode"]}"] = write["stemp"]
    "ret=OK"
  end
end
