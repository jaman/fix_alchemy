defmodule FixAlchemy.ParserTest do
  use ExUnit.Case
  alias FixAlchemy.Parser

  @spec_file Path.join([__DIR__, "..", "..", "..", "FIXFXCM10.xml"])

  setup do
    {spec_name, _modules} = Parser.init(spec_file: @spec_file)
    on_exit(fn -> Parser.cleanup() end)
    {:ok, spec_name: spec_name}
  end

  # Helper to build valid FIX message with correct body length
  defp build_fix_message(msg_type, fields) do
    body =
      ([{"35", msg_type}] ++ fields)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(<<1>>)

    body = body <> <<1>>
    body_length = byte_size(body)

    full_msg = "8=FIX.4.4#{<<1>>}9=#{body_length}#{<<1>>}#{body}"
    checksum = Parser.calculate_checksum(full_msg)
    full_msg <> "10=#{checksum}#{<<1>>}"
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

    test "handles unknown field tags", %{spec_name: spec_name} do
      msg = "8=FIX.4.4#{<<1>>}9999=custom#{<<1>>}10=000"
      processed = Parser.process_message(msg, spec_name)

      assert Map.has_key?(processed, :field_9999)
      assert processed.field_9999 == "custom"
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
    end
  end

  describe "performance" do
    test "parses single message in under 1ms" do
      msg = build_fix_message("X", [
        {"34", "123"},
        {"49", "FXCM"},
        {"50", "J10R9"},
        {"56", "MD_client1"},
        {"55", "EUR/USD"},
        {"270", "1.08280"}
      ])

      {time, _result} = :timer.tc(fn ->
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

      {time, {_buffer, messages}} = :timer.tc(fn ->
        Parser.parse(combined)
      end)

      assert length(messages) == 3
      # Should parse 3 messages in under 1000 microseconds (1ms)
      assert time < 1000, "Parsing 3 messages took #{time}µs, expected < 1000µs"
    end
  end
end
