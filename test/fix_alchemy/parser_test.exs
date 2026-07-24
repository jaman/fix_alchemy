defmodule FixAlchemy.ParserTest do
  use ExUnit.Case
  alias FixAlchemy.Parser

  @spec_file Path.join([__DIR__, "..", "..", "priv", "specs", "FIX44.xml"])

  setup do
    {spec_name, _modules} = Parser.init(spec_file: @spec_file)
    on_exit(fn -> Parser.cleanup() end)
    {:ok, spec_name: spec_name}
  end

  defp build_fix_message(msg_type, fields, begin_string \\ "FIX.4.4") do
    body =
      ([{"35", msg_type}] ++ fields)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(<<1>>)

    body = body <> <<1>>
    body_length = byte_size(body)

    full_msg = "8=#{begin_string}#{<<1>>}9=#{body_length}#{<<1>>}#{body}"
    checksum = Parser.calculate_checksum(full_msg)
    full_msg <> "10=#{checksum}#{<<1>>}"
  end

  defp byte_sum_checksum(msg) do
    msg
    |> :binary.bin_to_list()
    |> Enum.sum()
    |> rem(256)
    |> Integer.to_string()
    |> String.pad_leading(3, "0")
  end

  describe "parse/1" do
    test "parses a complete FIX message" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      {buffer, [parsed]} = Parser.parse(msg)

      assert buffer == ""
      assert String.contains?(parsed, "35=A")
    end

    test "handles partial messages" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      partial = String.slice(msg, 0, 20)
      {buffer, messages} = Parser.parse(partial)

      assert buffer != ""
      assert messages == []
    end

    test "handles multiple complete messages in one buffer" do
      msg1 = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      msg2 = build_fix_message("0", [{"49", "SENDER"}, {"56", "TARGET"}])

      {buffer, messages} = Parser.parse(msg1 <> msg2)

      assert buffer == ""
      assert length(messages) == 2
      assert Enum.at(messages, 0) |> String.contains?("35=A")
      assert Enum.at(messages, 1) |> String.contains?("35=0")
    end

    test "handles buffer with partial message at end" do
      complete = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      msg2 = build_fix_message("0", [{"49", "SENDER"}, {"56", "TARGET"}])
      partial = String.slice(msg2, 0, 20)

      {buffer, messages} = Parser.parse(complete <> partial)

      assert buffer == partial
      assert length(messages) == 1
      assert Enum.at(messages, 0) |> String.contains?("35=A")
    end

    test "handles previous buffer remainder with new complete messages" do
      msg1 = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      msg2 = build_fix_message("0", [{"49", "SENDER"}, {"56", "TARGET"}])

      # First call: partial message
      split_point = div(String.length(msg1), 2)
      partial1 = String.slice(msg1, 0, split_point)
      {buffer1, messages1} = Parser.parse(partial1)

      assert buffer1 != ""
      assert messages1 == []

      # Second call: remainder of first message + complete second message
      remainder = String.slice(msg1, split_point, String.length(msg1))
      {buffer2, messages2} = Parser.parse(buffer1 <> remainder <> msg2)

      assert buffer2 == ""
      assert length(messages2) == 2
      assert Enum.at(messages2, 0) |> String.contains?("35=A")
      assert Enum.at(messages2, 1) |> String.contains?("35=0")
    end

    test "handles complex TCP stream scenario: partial + complete + partial" do
      msg1 = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      msg2 = build_fix_message("0", [{"49", "SENDER"}, {"56", "TARGET"}])
      msg3 = build_fix_message("1", [{"49", "SENDER"}, {"56", "TARGET"}])

      # First packet: partial message
      packet1 = String.slice(msg1, 0, 15)
      {buffer1, msgs1} = Parser.parse(packet1)
      assert msgs1 == []
      assert buffer1 != ""

      # Second packet: rest of msg1 + complete msg2 + start of msg3
      remainder1 = String.slice(msg1, 15, String.length(msg1))
      partial3 = String.slice(msg3, 0, 20)
      packet2 = remainder1 <> msg2 <> partial3

      {buffer2, msgs2} = Parser.parse(buffer1 <> packet2)

      assert length(msgs2) == 2
      assert buffer2 == partial3
      assert Enum.at(msgs2, 0) |> String.contains?("35=A")
      assert Enum.at(msgs2, 1) |> String.contains?("35=0")
    end
  end

  describe "parse/1 returns exact wire bytes" do
    test "parsed message is byte-identical to the original" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      {"", [parsed]} = Parser.parse(msg)

      assert parsed == msg
    end

    test "preserves zero-padded body length instead of normalizing it" do
      body = "35=A#{<<1>>}49=SENDER#{<<1>>}"
      padded_length = String.pad_leading("#{byte_size(body)}", 3, "0")
      msg = "8=FIX.4.4#{<<1>>}9=#{padded_length}#{<<1>>}#{body}10=000#{<<1>>}"

      {"", [parsed]} = Parser.parse(msg)

      assert parsed == msg
      assert String.contains?(parsed, "9=#{padded_length}")
    end
  end

  describe "parse/1 body length beyond five digits" do
    test "parses a message with a six-digit body length" do
      big_value = String.duplicate("Z", 150_000)
      msg = build_fix_message("y", [{"49", "SENDER"}, {"58", big_value}])

      {buffer, [parsed]} = Parser.parse(msg)

      assert buffer == ""
      assert parsed == msg
    end

    test "buffers an eight-digit body length message until complete" do
      msg = "8=FIX.4.4#{<<1>>}9=12345678#{<<1>>}35=y#{<<1>>}58=partial"

      {buffer, messages} = Parser.parse(msg)

      assert messages == []
      assert buffer == msg
    end

    test "treats a body length beyond ten digits as garbled and recovers" do
      garbled = "8=FIX.4.4#{<<1>>}9=12345678901#{<<1>>}35=0#{<<1>>}10=000#{<<1>>}"
      valid = build_fix_message("A", [{"49", "SENDER"}])

      {buffer, messages} = Parser.parse(garbled <> valid)

      assert buffer == ""
      assert [parsed] = messages
      assert parsed == valid
    end
  end

  describe "parse/1 begin string variants" do
    test "parses FIXT.1.1 messages" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"1128", "9"}], "FIXT.1.1")

      {"", [parsed]} = Parser.parse(msg)

      assert parsed == msg
      assert Parser.extract_msg_type(parsed) == "A"
    end
  end

  describe "parse/1 garbled data recovery" do
    test "skips a message with non-digit body length and parses the next one" do
      garbled = "8=FIX.4.4#{<<1>>}9=1A#{<<1>>}35=0#{<<1>>}10=000#{<<1>>}"
      valid = build_fix_message("A", [{"49", "SENDER"}])

      {buffer, messages} = Parser.parse(garbled <> valid)

      assert buffer == ""
      assert [parsed] = messages
      assert parsed == valid
    end

    test "skips a message whose body length does not land on the checksum trailer" do
      body = "35=0#{<<1>>}49=SENDER#{<<1>>}"
      lying_length = byte_size(body) + 5
      garbled = "8=FIX.4.4#{<<1>>}9=#{lying_length}#{<<1>>}#{body}10=123#{<<1>>}"
      valid = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])

      {buffer, messages} = Parser.parse(garbled <> valid)

      assert buffer == ""
      assert [parsed] = messages
      assert parsed == valid
    end

    test "does not crash on junk that never contains a FIX header" do
      {buffer, messages} = Parser.parse("complete garbage with no header at all")

      assert messages == []
      assert byte_size(buffer) <= 4
    end

    test "keeps a possible header prefix at the tail of junk" do
      {buffer, messages} = Parser.parse("garbage then 8=FI")

      assert messages == []
      assert buffer == "8=FI"
    end
  end

  describe "checksum_valid?/1" do
    test "returns true for a correctly checksummed message" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])

      assert Parser.checksum_valid?(msg)
    end

    test "returns false when message content is corrupted" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      corrupted = String.replace(msg, "SENDER", "SENDEQ")

      refute Parser.checksum_valid?(corrupted)
    end

    test "returns false for a message without a checksum trailer" do
      refute Parser.checksum_valid?("8=FIX.4.4#{<<1>>}35=A#{<<1>>}")
    end
  end

  describe "process_message/2" do
    test "converts FIX message to structured map", %{spec_name: spec_name} do
      msg = "8=FIX.4.4#{<<1>>}35=A#{<<1>>}49=SENDER#{<<1>>}56=TARGET#{<<1>>}10=000"
      processed = Parser.process_message(msg, spec_name)

      assert processed.begin_string == "FIX.4.4"
      assert processed.msg_type == "A"
      assert processed.sender_comp_id == "SENDER"
      assert processed.target_comp_id == "TARGET"
    end

    test "handles unknown message types", %{spec_name: spec_name} do
      msg = "8=FIX.4.4#{<<1>>}35=ZZ#{<<1>>}49=SENDER#{<<1>>}10=000"
      processed = Parser.process_message(msg, spec_name)

      assert processed.msg_type == "ZZ"
    end

    test "keeps unknown field tags under their tag string without creating atoms", %{
      spec_name: spec_name
    } do
      msg = "8=FIX.4.4#{<<1>>}424242=custom#{<<1>>}10=000"
      processed = Parser.process_message(msg, spec_name)

      assert processed["424242"] == "custom"

      assert_raise ArgumentError, fn ->
        String.to_existing_atom("field_424242")
      end
    end
  end

  describe "process_message/2 data fields" do
    test "decodes a data field containing SOH bytes intact", %{spec_name: spec_name} do
      encoded_text = "ab#{<<1>>}cd"

      msg =
        build_fix_message("8", [
          {"11", "ORD1"},
          {"39", "0"},
          {"354", "#{byte_size(encoded_text)}"},
          {"355", encoded_text},
          {"55", "EUR/USD"}
        ])

      processed = Parser.process_message(msg, spec_name)

      assert processed.encoded_text == encoded_text
      assert processed.symbol == "EUR/USD"
      assert processed.cl_ord_id == "ORD1"
    end

    test "spec reports which message types can carry data fields", %{spec_name: spec_name} do
      messages_module = Module.concat([FixAlchemy.Generated, Macro.camelize(spec_name), Messages])

      assert messages_module.has_data_fields?("8")
      refute messages_module.has_data_fields?("0")
      refute messages_module.has_data_fields?(nil)
    end

    test "spec reports which tags are data-typed", %{spec_name: spec_name} do
      fields_module = Module.concat([FixAlchemy.Generated, Macro.camelize(spec_name), Fields])

      assert fields_module.data_tag?("355")
      assert fields_module.data_tag?("96")
      refute fields_module.data_tag?("55")
    end

    test "falls back to tolerant parsing on a malformed segment without crashing", %{
      spec_name: spec_name
    } do
      msg =
        "8=FIX.4.4#{<<1>>}35=ZZ#{<<1>>}55=EUR/USD#{<<1>>}notagvalue#{<<1>>}49=SENDER#{<<1>>}10=000#{<<1>>}"

      processed = Parser.process_message(msg, spec_name)

      assert processed.symbol == "EUR/USD"
      assert processed.sender_comp_id == "SENDER"
    end
  end

  describe "process_message/2 absent groups" do
    test "a message whose repeating groups are absent yields empty lists", %{spec_name: spec_name} do
      raw =
        "8=FIX.4.4|9=100|35=8|34=45|49=FXCM|56=CLIENT|37=ORD123|11=CL456|17=EX789|39=2|150=F|55=EUR/USD|54=1|38=1000|151=0|10=000|"
        |> String.replace("|", <<1>>)

      result = Parser.process_message(raw, spec_name)

      assert result.ord_status == "2"
      assert result.symbol == "EUR/USD"

      for {_key, value} <- result, is_list(value) do
        assert value == []
      end
    end

    test "an execution report with a present group still parses its entries", %{
      spec_name: spec_name
    } do
      raw =
        "8=FIX.4.4|9=120|35=8|34=45|49=FXCM|56=CLIENT|37=ORD1|11=CL1|17=EX1|39=2|150=F|55=EUR/USD|54=1|453=1|448=PARTY_A|447=D|452=1|10=000|"
        |> String.replace("|", <<1>>)

      result = Parser.process_message(raw, spec_name)

      assert is_list(result.no_party_i_ds)
      assert [%{party_id: "PARTY_A"}] = result.no_party_i_ds
    end
  end

  describe "process_message/2 group parsing" do
    test "parses repeating groups in market data message", %{spec_name: spec_name} do
      raw =
        "8=FIX.4.4|9=301|35=X|34=9|49=FXCM|268=2|279=1|269=0|55=EUR/USD|270=1.08280|279=1|269=1|55=EUR/USD|270=1.08283|10=232|"
        |> String.replace("|", <<1>>)

      result = Parser.process_message(raw, spec_name)

      assert is_list(result.no_md_entries)
      assert length(result.no_md_entries) == 2

      [bid_entry, ask_entry] = result.no_md_entries
      assert bid_entry.md_entry_type == "0"
      assert bid_entry.md_entry_px == "1.08280"
      assert ask_entry.md_entry_type == "1"
      assert ask_entry.md_entry_px == "1.08283"
    end
  end

  describe "extract_msg_type/1" do
    test "extracts msg_type from raw FIX message" do
      msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])
      assert Parser.extract_msg_type(msg) == "A"
    end

    test "extracts multi-char msg_type" do
      msg = build_fix_message("BE", [{"553", "user"}, {"554", "pass"}])
      assert Parser.extract_msg_type(msg) == "BE"
    end

    test "returns nil for message without tag 35" do
      assert Parser.extract_msg_type("8=FIX.4.4#{<<1>>}9=0#{<<1>>}10=000#{<<1>>}") == nil
    end
  end

  describe "calculate_checksum/1" do
    test "calculates correct checksum" do
      msg = "8=FIX.4.4#{<<1>>}9=40#{<<1>>}35=A#{<<1>>}49=SENDER#{<<1>>}56=TARGET#{<<1>>}"
      checksum = Parser.calculate_checksum(msg)

      assert String.length(checksum) == 3
      assert String.match?(checksum, ~r/^\d{3}$/)
      assert checksum == byte_sum_checksum(msg)
    end

    test "sums bytes not codepoints for multi-byte UTF-8 content" do
      msg = "8=FIX.4.4#{<<1>>}58=Ordre exécuté#{<<1>>}"

      assert Parser.calculate_checksum(msg) == byte_sum_checksum(msg)
    end

    test "handles bytes that are not valid UTF-8" do
      msg = <<56, 61, 233, 1, 53, 56, 61, 200, 1>>

      assert Parser.calculate_checksum(msg) == byte_sum_checksum(msg)
    end
  end

  describe "performance" do
    test "parses single message in under 1ms" do
      msg =
        build_fix_message("X", [
          {"34", "123"},
          {"49", "FXCM"},
          {"50", "J10R9"},
          {"56", "MD_client1"},
          {"55", "EUR/USD"},
          {"270", "1.08280"}
        ])

      {time, _result} =
        :timer.tc(fn ->
          Parser.parse(msg)
        end)

      # Should parse in under 1000 microseconds (1ms)
      assert time < 1000, "Parsing took #{time}µs, expected < 1000µs"
    end

    test "parses multiple messages in under 1ms total" do
      msg1 = build_fix_message("X", [{"34", "1"}, {"49", "FXCM"}, {"55", "EUR/USD"}])
      msg2 = build_fix_message("X", [{"34", "2"}, {"49", "FXCM"}, {"55", "GBP/USD"}])
      msg3 = build_fix_message("X", [{"34", "3"}, {"49", "FXCM"}, {"55", "USD/JPY"}])

      combined = msg1 <> msg2 <> msg3

      {time, {_buffer, messages}} =
        :timer.tc(fn ->
          Parser.parse(combined)
        end)

      assert length(messages) == 3
      # Should parse 3 messages in under 1000 microseconds (1ms)
      assert time < 1000, "Parsing 3 messages took #{time}µs, expected < 1000µs"
    end
  end
end
