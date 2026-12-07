defmodule ConfigsBench do
  @moduledoc false

  alias FixAlchemy.Parser
  alias FixAlchemy.Sequence

  @soh <<1>>
  @iterations 200_000

  defp build(msg_type, fields) do
    body =
      ([{"35", msg_type}] ++ fields)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(@soh)

    body = body <> @soh
    framed = "8=FIX.4.4#{@soh}9=#{byte_size(body)}#{@soh}#{body}"
    framed <> "10=#{Parser.calculate_checksum(framed)}#{@soh}"
  end

  defp samples do
    [
      {"Heartbeat (0)", build("0", [{"49", "FXCM"}, {"56", "CLIENT"}, {"34", "12"}])},
      {"MDIncrementalRefresh (X)",
       build("X", [
         {"34", "123"},
         {"49", "FXCM"},
         {"56", "CLIENT"},
         {"268", "2"},
         {"279", "1"},
         {"269", "0"},
         {"55", "EUR/USD"},
         {"270", "1.08280"},
         {"279", "1"},
         {"269", "1"},
         {"55", "EUR/USD"},
         {"270", "1.08283"}
       ])},
      {"ExecutionReport (8)",
       build("8", [
         {"34", "45"},
         {"49", "FXCM"},
         {"56", "CLIENT"},
         {"37", "ORD123"},
         {"11", "CL456"},
         {"39", "2"},
         {"150", "F"},
         {"55", "EUR/USD"},
         {"54", "1"},
         {"38", "1000"},
         {"44", "1.08280"},
         {"151", "0"}
       ])}
    ]
  end

  def run do
    {spec_name, _} =
      Parser.init(spec_file: Path.join([File.cwd!(), "examples", "specs", "FIX44.xml"]) |> Path.expand())

    configs = [
      {"all off (frame + route)", &all_off/2},
      {"validated, no decode (checksum + seq + route)", &validated_no_decode/2},
      {"all on (checksum + seq + full struct decode)", &all_on/2}
    ]

    Enum.each(configs, fn {label, fun} ->
      IO.puts("\n=== #{label} ===")
      IO.puts("#{String.pad_trailing("message", 28)}  ns/call    msg/s/core")

      Enum.each(samples(), fn {msg_label, msg} ->
        ns = time(fn -> fun.(msg, spec_name) end)
        mps = round(1_000_000_000 / ns)

        IO.puts("#{String.pad_trailing(msg_label, 28)}  #{pad(ns)}   #{format_mps(mps)}")
      end)
    end)
  end

  defp all_off(msg, _spec_name) do
    {_buffer, [raw]} = Parser.parse(msg)
    Parser.extract_msg_type(raw)
  end

  defp validated_no_decode(msg, _spec_name) do
    {_buffer, [raw]} = Parser.parse(msg)
    _valid? = Parser.checksum_valid?(raw)
    {:process, _seq} = Sequence.receive_inbound(Sequence.new(), 1, raw)
    Parser.extract_msg_type(raw)
  end

  defp all_on(msg, spec_name) do
    {_buffer, [raw]} = Parser.parse(msg)
    _valid? = Parser.checksum_valid?(raw)
    {:process, _seq} = Sequence.receive_inbound(Sequence.new(), 1, raw)
    Parser.process_message(raw, spec_name)
  end

  defp time(fun) do
    {us, _} = :timer.tc(fn -> for _ <- 1..@iterations, do: fun.() end)
    us * 1000 / @iterations
  end

  defp pad(ns), do: String.pad_leading("#{Float.round(ns, 0) |> trunc()}", 6)

  defp format_mps(mps) do
    cond do
      mps >= 1_000_000 -> "#{Float.round(mps / 1_000_000, 2)}M"
      mps >= 1_000 -> "#{Float.round(mps / 1_000, 0) |> trunc()}k"
      true -> "#{mps}"
    end
  end
end

ConfigsBench.run()
