defmodule FixAlchemy.DualDictionaryTest do
  use ExUnit.Case

  alias FixAlchemy.Client
  alias FixAlchemy.FakeFixServer
  alias FixAlchemy.Generator
  alias FixAlchemy.Parser
  alias FixAlchemy.SessionSupervisor
  alias FixAlchemy.SpecParser

  @transport_spec Path.join([__DIR__, "..", "..", "examples", "specs", "FIXT1.1.xml"])
  @application_spec Path.join([__DIR__, "..", "..", "examples", "specs", "FIX50SP2.xml"])
  @versioned_spec Path.join([__DIR__, "..", "..", "examples", "specs", "FIX44.xml"])
  @soh <<1>>

  defp fixt_session do
    Parser.init(spec_file: @transport_spec, app_spec_file: @application_spec)
  end

  defp frame(msg_type, fields) do
    body =
      [{"35", msg_type}, {"49", "VENUE"}, {"56", "CLIENT"}, {"34", "2"} | fields]
      |> Enum.map_join(@soh, fn {tag, value} -> "#{tag}=#{value}" end)
      |> Kernel.<>(@soh)

    header = "8=FIXT.1.1#{@soh}9=#{byte_size(body)}#{@soh}" <> body
    header <> "10=#{Parser.calculate_checksum(header)}#{@soh}"
  end

  describe "a FIXT.1.1 transport dictionary paired with a FIX.5.0SP2 application dictionary" do
    test "generates one module set named after both dictionaries" do
      {spec_name, modules} = fixt_session()

      assert spec_name == "fixt1_1_fix50_sp2"

      assert modules == [
               FixAlchemy.Generated.Fixt11Fix50Sp2.Fields,
               FixAlchemy.Generated.Fixt11Fix50Sp2.Groups,
               FixAlchemy.Generated.Fixt11Fix50Sp2.Messages,
               FixAlchemy.Generated.Fixt11Fix50Sp2.Meta
             ]
    end

    test "decodes a session message that only the transport dictionary defines" do
      {spec_name, _modules} = fixt_session()

      logon = frame("A", [{"98", "0"}, {"108", "30"}, {"141", "Y"}, {"1137", "9"}])

      decoded = Parser.process_message(logon, spec_name)

      assert decoded.msg_type == "A"
      assert decoded.encrypt_method == "0"
      assert decoded.heart_bt_int == "30"
      assert decoded.reset_seq_num_flag == "Y"
      assert decoded.default_appl_ver_id == "9"
    end

    test "decodes an application message that only the application dictionary defines" do
      {spec_name, _modules} = fixt_session()

      report =
        frame("8", [
          {"37", "ORD-1"},
          {"11", "CL-1"},
          {"17", "EX-1"},
          {"150", "F"},
          {"39", "2"},
          {"55", "EUR/USD"},
          {"54", "1"},
          {"151", "0"},
          {"14", "1000"},
          {"6", "1.0829"},
          {"60", "20260727-10:15:00.000"}
        ])

      decoded = Parser.process_message(report, spec_name)

      assert decoded.msg_type == "8"
      assert decoded.order_id == "ORD-1"
      assert decoded.cl_ord_id == "CL-1"
      assert decoded.exec_id == "EX-1"
      assert decoded.exec_type == "F"
      assert decoded.ord_status == "2"
      assert decoded.symbol == "EUR/USD"
      assert decoded.side == "1"
      assert decoded.leaves_qty == "0"
      assert decoded.cum_qty == "1000"
      assert decoded.avg_px == "1.0829"
    end

    test "parses a repeating group defined by the application dictionary" do
      {spec_name, _modules} = fixt_session()

      snapshot =
        frame("W", [
          {"262", "REQ-1"},
          {"55", "EUR/USD"},
          {"779", "20260727-10:15:00.000"},
          {"268", "2"},
          {"269", "0"},
          {"270", "1.08281"},
          {"271", "1000000"},
          {"269", "1"},
          {"270", "1.08294"},
          {"271", "2000000"}
        ])

      decoded = Parser.process_message(snapshot, spec_name)

      assert [bid, offer] = decoded.no_md_entries
      assert bid == %{md_entry_type: "0", md_entry_px: "1.08281", md_entry_size: "1000000"}
      assert offer == %{md_entry_type: "1", md_entry_px: "1.08294", md_entry_size: "2000000"}
    end

    test "resolves named fields and required fields from both dictionaries" do
      {_spec_name, [fields_module, _groups, messages_module, _meta]} = fixt_session()

      assert fields_module.name_to_tag(:cl_ord_id) == "11"
      assert fields_module.name_to_tag(:ord_type) == "40"
      assert fields_module.name_to_tag(:md_entry_px) == "270"
      assert fields_module.name_to_tag(:heart_bt_int) == "108"
      assert fields_module.name_to_tag(:default_appl_ver_id) == "1137"

      assert messages_module.defined?("A")
      assert messages_module.defined?("D")
      assert Enum.sort(messages_module.required_fields("D")) == ["11", "40", "54", "60"]
      assert Enum.sort(messages_module.required_fields("A")) == ["108", "1137", "98"]
    end

    test "keeps the session layer's field definitions and gains the application enums" do
      {_spec_name, [fields_module, _groups, _messages, _meta]} = fixt_session()

      session_statuses = fields_module.field_values("1409")

      assert fields_module.tag_to_name("35") == :msg_type
      assert %{enum: "D", description: "NEW_ORDER_SINGLE"} in fields_module.field_values("35")
      assert %{enum: "4", description: "SESSION_LOGOUT_COMPLETE"} in session_statuses
      assert %{enum: "1", description: "MARKET"} in fields_module.field_values("40")
      assert fields_module.data_tag?("96")
      assert fields_module.tag_to_name("270") == :md_entry_px
    end

    test "frames messages whose begin string is FIXT.1.1" do
      logon = frame("A", [{"98", "0"}, {"108", "30"}])
      heartbeat = frame("0", [{"112", "PING"}])
      partial = binary_part(heartbeat, 0, 12)

      {buffer, messages} = Parser.parse(logon <> heartbeat <> partial)

      assert messages == [logon, heartbeat]
      assert buffer == partial
      assert Parser.checksum_valid?(logon)
    end

    test "a session states the begin string its dictionary declares, unconfigured" do
      {:ok, server} = FakeFixServer.start_link(self())
      connection_id = "dual_#{System.unique_integer([:positive])}"

      opts = [
        connection_id: connection_id,
        host: "127.0.0.1",
        port: FakeFixServer.port(server),
        username: "user",
        password: "pass",
        sender_comp_id: "TESTCLIENT",
        target_comp_id: "FAKE",
        user_on_login: true,
        heartbeat_interval: 1,
        default_appl_ver_id: "9",
        spec_file: @transport_spec,
        app_spec_file: @application_spec
      ]

      start_supervised!({SessionSupervisor, opts}, restart: :temporary)
      assert_receive :fix_server_connected, 2000

      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))
      assert String.starts_with?(logon, "8=FIXT.1.1")
    end
  end

  describe "a session running on both dictionaries" do
    setup do
      {:ok, server} = FakeFixServer.start_link(self())
      connection_id = "dual_#{System.unique_integer([:positive])}"

      opts = [
        connection_id: connection_id,
        host: "127.0.0.1",
        port: FakeFixServer.port(server),
        username: "user",
        password: "pass",
        sender_comp_id: "TESTCLIENT",
        target_comp_id: "FAKE",
        user_on_login: true,
        heartbeat_interval: 1,
        fix_version: "FIXT.1.1",
        default_appl_ver_id: "9",
        spec_file: @transport_spec,
        app_spec_file: @application_spec
      ]

      start_supervised!({SessionSupervisor, opts}, restart: :temporary)
      assert_receive :fix_server_connected, 2000

      [{client, _}] = Registry.lookup(FixAlchemy.Registry, {connection_id, :trading})

      {:ok, server: server, client: client}
    end

    test "sends an application message built from named fields", ctx do
      logon = await_message(&(Parser.extract_msg_type(&1) == "A"))
      assert String.starts_with?(logon, "8=FIXT.1.1")

      :ok = Client.subscribe(ctx.client, self(), "A")
      FakeFixServer.send_raw(ctx.server, FakeFixServer.build("A", [{"98", "0"}, {"108", "1"}]))
      assert_receive {:fix, "A", _raw, _meta}, 2000

      Client.send_custom_message(
        ctx.client,
        {"D",
         [
           {:cl_ord_id, "CL-42"},
           {:symbol, "EUR/USD"},
           {:side, "1"},
           {:order_qty, "1000"},
           {:ord_type, "2"},
           {:price, "1.0828"},
           {:transact_time, "20260727-10:15:00.000"}
         ]}
      )

      order = await_message(&(Parser.extract_msg_type(&1) == "D"))
      fields = Parser.split_fields(order)

      assert String.starts_with?(order, "8=FIXT.1.1")
      assert {"11", "CL-42"} in fields
      assert {"55", "EUR/USD"} in fields
      assert {"38", "1000"} in fields
      assert {"40", "2"} in fields
      assert {"44", "1.0828"} in fields
    end
  end

  describe "merging a transport dictionary with an application dictionary" do
    setup do
      transport = %{
        version: %{major: "1", minor: "1"},
        fields: %{
          "35" => %{name: "MsgType", type: "STRING", enums: [%{enum: "A", description: "LOGON"}]},
          "108" => %{name: "HeartBtInt", type: "INT", enums: []}
        },
        message_types: %{
          "A" => %{name: "Logon", category: "admin", structure: [{:field, "HeartBtInt", true}]}
        },
        components: %{"HopGrp" => [{:field, "HopCompID", false}]},
        groups: %{},
        header: [{:field, "MsgType", true}, {:field, "SenderCompID", true}],
        trailer: [{:field, "CheckSum", true}]
      }

      application = %{
        version: %{major: "5", minor: "0"},
        fields: %{
          "35" => %{
            name: "MessageType",
            type: "CHAR",
            enums: [%{enum: "A", description: "LOGON_APP"}, %{enum: "D", description: "ORDER"}]
          },
          "11" => %{name: "ClOrdID", type: "STRING", enums: []}
        },
        message_types: %{
          "A" => %{name: "VendorLogon", category: "app", structure: []},
          "D" => %{
            name: "NewOrderSingle",
            category: "app",
            structure: [{:field, "ClOrdID", true}]
          }
        },
        components: %{"Instrument" => [{:field, "Symbol", false}]},
        groups: %{},
        header: [],
        trailer: []
      }

      {:ok, transport: transport, application: application}
    end

    test "the transport dictionary defines the session layer", ctx do
      merged = SpecParser.merge(ctx.transport, ctx.application)

      assert merged.fields["35"].name == "MsgType"
      assert merged.fields["35"].type == "STRING"
      assert merged.message_types["A"].name == "Logon"
      assert merged.version == ctx.transport.version
    end

    test "the application dictionary defines everything the transport one does not", ctx do
      merged = SpecParser.merge(ctx.transport, ctx.application)

      assert merged.fields["11"].name == "ClOrdID"
      assert merged.fields["108"].name == "HeartBtInt"
      assert merged.message_types["D"].name == "NewOrderSingle"
      assert Map.keys(merged.components) |> Enum.sort() == ["HopGrp", "Instrument"]
    end

    test "the transport dictionary's header and trailer win", ctx do
      merged = SpecParser.merge(ctx.transport, ctx.application)

      assert merged.header == ctx.transport.header
      assert merged.trailer == ctx.transport.trailer
    end

    test "an application header is used when the transport declares none", ctx do
      transport = %{ctx.transport | header: [], trailer: []}
      application = %{ctx.application | header: [{:field, "ApplVerID", false}]}

      merged = SpecParser.merge(transport, application)

      assert merged.header == [{:field, "ApplVerID", false}]
    end

    test "a shared field keeps every value either dictionary enumerates", ctx do
      merged = SpecParser.merge(ctx.transport, ctx.application)

      assert merged.fields["35"].enums == [
               %{enum: "A", description: "LOGON"},
               %{enum: "D", description: "ORDER"}
             ]
    end
  end

  describe "a single application dictionary" do
    test "generates the modules it always did" do
      {spec_name, modules} = Parser.init(spec_file: @versioned_spec)

      assert spec_name == "fix44"

      assert modules == [
               FixAlchemy.Generated.Fix44.Fields,
               FixAlchemy.Generated.Fix44.Groups,
               FixAlchemy.Generated.Fix44.Messages,
               FixAlchemy.Generated.Fix44.Meta
             ]

      assert Generator.spec_name(@versioned_spec) == "fix44"

      [fields_module, _groups, messages_module, _meta] = modules

      assert messages_module.defined?("D")
      assert messages_module.defined?("A")
      assert fields_module.name_to_tag(:cl_ord_id) == "11"
      assert fields_module.name_to_tag(:default_appl_ver_id) == nil
    end
  end

  describe "caching a dictionary pair" do
    setup do
      dir = Path.join(System.tmp_dir!(), "fix_alchemy_pair_#{System.unique_integer([:positive])}")
      File.mkdir_p!(dir)
      on_exit(fn -> File.rm_rf!(dir) end)

      {:ok, dir: dir, unique: System.unique_integer([:positive])}
    end

    test "regenerates when the application dictionary changes", ctx do
      transport = write_transport(ctx.dir, "PairT#{ctx.unique}")
      application = write_application(ctx.dir, "PairA#{ctx.unique}", "")

      [fields_module | _] = generate_quietly({transport, application})
      assert fields_module.name_to_tag(:price) == nil

      write_application(
        ctx.dir,
        "PairA#{ctx.unique}",
        "<field number='44' name='Price' type='PRICE' />"
      )

      age(application)

      [reloaded | _] = generate_quietly({transport, application})
      assert reloaded.name_to_tag(:price) == "44"
    end

    test "regenerates when the transport dictionary changes", ctx do
      transport = write_transport(ctx.dir, "PairU#{ctx.unique}")
      application = write_application(ctx.dir, "PairB#{ctx.unique}", "")

      [fields_module | _] = generate_quietly({transport, application})
      assert fields_module.name_to_tag(:test_req_id) == nil

      write_transport(
        ctx.dir,
        "PairU#{ctx.unique}",
        "<field number='112' name='TestReqID' type='STRING' />"
      )

      age(transport)

      [reloaded | _] = generate_quietly({transport, application})
      assert reloaded.name_to_tag(:test_req_id) == "112"
    end
  end

  defp write_transport(dir, basename, extra_fields \\ "") do
    path = Path.join(dir, basename <> ".xml")

    File.write!(path, """
    <fix type='FIXT' major='1' minor='1'>
     <messages>
      <message name='Logon' msgtype='A' msgcat='admin'>
       <field name='HeartBtInt' required='Y' />
      </message>
     </messages>
     <components />
     <fields>
      <field number='108' name='HeartBtInt' type='INT' />
      #{extra_fields}
     </fields>
    </fix>
    """)

    path
  end

  defp write_application(dir, basename, extra_fields) do
    path = Path.join(dir, basename <> ".xml")

    File.write!(path, """
    <fix type='FIX' major='5' minor='0' servicepack='2'>
     <messages>
      <message name='NewOrderSingle' msgtype='D' msgcat='app'>
       <field name='ClOrdID' required='Y' />
      </message>
     </messages>
     <components />
     <fields>
      <field number='11' name='ClOrdID' type='STRING' />
      #{extra_fields}
     </fields>
    </fix>
    """)

    path
  end

  defp age(path) do
    File.touch!(path, System.os_time(:second) + 60)
  end

  defp generate_quietly(source) do
    ExUnit.CaptureIO.capture_io(:stderr, fn ->
      send(self(), {:generated, Generator.generate(source)})
    end)

    receive do
      {:generated, {:ok, modules}} -> modules
    after
      0 -> flunk("dictionary generation returned no modules")
    end
  end

  defp await_message(matcher, timeout \\ 3000) do
    deadline = System.monotonic_time(:millisecond) + timeout
    do_await(matcher, deadline)
  end

  defp do_await(matcher, deadline) do
    remaining = max(deadline - System.monotonic_time(:millisecond), 0)

    receive do
      {:server_received, message} ->
        if matcher.(message), do: message, else: do_await(matcher, deadline)
    after
      remaining -> flunk("expected FIX message was not received in time")
    end
  end
end
