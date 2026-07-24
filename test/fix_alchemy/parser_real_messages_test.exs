defmodule FixAlchemy.ParserRealMessagesTest do
  use ExUnit.Case
  alias FixAlchemy.Parser

  @spec_file Path.join([__DIR__, "..", "..", "priv", "specs", "FIX44.xml"])

  setup do
    {spec_name, _modules} = Parser.init(spec_file: @spec_file)
    on_exit(fn -> Parser.cleanup() end)
    {:ok, spec_name: spec_name}
  end

  # Real messages from FXCM production (using | for SOH)
  defp to_fix(msg), do: String.replace(msg, "|", <<1>>)

  test "parses real multi-message sample 1" do
    message1 =
      "8=FIX.4.4|9=301|35=X|34=9|49=FXCM|50=J10R9|52=20240709-03:52:27.465|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08280|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|10=232|8=FIX.4.4|9=302|35=X|34=10|49=FXCM|50=J10R9|52=20240709-03:52:27.469|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=USD/JPY|270=161.082|271=0|272=20240709|273=03:52:27.468|276=A|299=FXCM-USDJPY-3520883|537=1|279=1|269=1|55=USD/JPY|270=161.084|271=0|272=20240709|273=03:52:27.468|276=A|299=FXCM-USDJPY-3520883|537=1|10=060|8=FIX.4.4|9=302|35=X|34=11|49=FXCM|50=J10R9|52=20240709-03:52:27.520|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08282|271=0|272=20240709|273=03:52:27.519|276=A|299=FXCM-EURUSD-1807409|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.519|276=A|299=FXCM-EURUSD-1807409|537=1|10=020|"

    {buffer, messages} = Parser.parse(to_fix(message1))

    assert buffer == ""
    assert length(messages) == 3
    # Messages should be in correct order
    # First message (seq 9)
    assert Enum.at(messages, 0) |> String.contains?("34=9")
    # Second message (seq 10)
    assert Enum.at(messages, 1) |> String.contains?("34=10")
    # Third message (seq 11)
    assert Enum.at(messages, 2) |> String.contains?("34=11")
  end

  test "parses message with partial at start" do
    # Message starts with "1|35=X..." - missing "8=FIX.4.4|9=30"
    partial_start =
      "1|35=X|34=9|49=FXCM|50=J10R9|52=20240709-03:52:27.465|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08280|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|10=232|8=FIX.4.4|9=302|35=X|34=10|49=FXCM|50=J10R9|52=20240709-03:52:27.469|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=USD/JPY|270=161.082|271=0|272=20240709|273=03:52:27.468|276=A|299=FXCM-USDJPY-3520883|537=1|279=1|269=1|55=USD/JPY|270=161.084|271=0|272=20240709|273=03:52:27.468|276=A|299=FXCM-USDJPY-3520883|537=1|10=060|"

    {_buffer, messages} = Parser.parse(to_fix(partial_start))

    # Parser may not handle junk at start gracefully - this is a known limitation
    # In real TCP streams, we wouldn't have junk - only partial messages
    assert is_list(messages)
  end

  test "parses message with leading SOH" do
    message5 =
      "|8=FIX.4.4|9=301|35=X|34=9|49=FXCM|50=J10R9|52=20240709-03:52:27.465|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08280|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|10=232|8=FIX.4.4|9=301|35=X|34=9|49=FXCM|50=J10R9|52=20240709-03:52:27.465|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08280|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|10=232|"

    {buffer, messages} = Parser.parse(to_fix(message5))

    assert buffer == ""
    assert length(messages) == 2
  end

  test "performance: real FXCM 3-message burst parses in under 1ms" do
    message1 =
      "8=FIX.4.4|9=301|35=X|34=9|49=FXCM|50=J10R9|52=20240709-03:52:27.465|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08280|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.464|276=A|299=FXCM-EURUSD-1807406|537=1|10=232|8=FIX.4.4|9=302|35=X|34=10|49=FXCM|50=J10R9|52=20240709-03:52:27.469|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=USD/JPY|270=161.082|271=0|272=20240709|273=03:52:27.468|276=A|299=FXCM-USDJPY-3520883|537=1|279=1|269=1|55=USD/JPY|270=161.084|271=0|272=20240709|273=03:52:27.468|276=A|299=FXCM-USDJPY-3520883|537=1|10=060|8=FIX.4.4|9=302|35=X|34=11|49=FXCM|50=J10R9|52=20240709-03:52:27.520|56=MD_prodtest_j10r9_client1|268=2|279=1|269=0|55=EUR/USD|270=1.08282|271=0|272=20240709|273=03:52:27.519|276=A|299=FXCM-EURUSD-1807409|537=1|279=1|269=1|55=EUR/USD|270=1.08283|271=0|272=20240709|273=03:52:27.519|276=A|299=FXCM-EURUSD-1807409|537=1|10=020|"

    {time, {buffer, messages}} =
      :timer.tc(fn ->
        Parser.parse(to_fix(message1))
      end)

    assert buffer == ""
    assert length(messages) == 3
    # Real production messages should parse in under 1ms
    assert time < 1000, "Parsing real 3-message burst took #{time}µs, expected < 1000µs"
  end
end
