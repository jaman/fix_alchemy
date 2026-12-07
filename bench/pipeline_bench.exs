defmodule PipelineBench do
  @moduledoc false

  @soh <<1>>
  @iterations 200_000

  defp build(msg_type, fields) do
    body =
      ([{"35", msg_type}] ++ fields)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(@soh)

    body = body <> @soh
    framed = "8=FIX.4.4#{@soh}9=#{byte_size(body)}#{@soh}#{body}"
    framed <> "10=#{FixAlchemy.Parser.calculate_checksum(framed)}#{@soh}"
  end

  defp samples do
    [
      {"Heartbeat (0)", build("0", [{"49", "FXCM"}, {"56", "CLIENT"}, {"34", "12"}])},
      {"Logon (A)",
       build("A", [{"49", "FXCM"}, {"56", "CLIENT"}, {"34", "1"}, {"98", "0"}, {"108", "30"}])},
      {"MDIncrementalRefresh (X)",
       build("X", [
         {"34", "123"},
         {"49", "FXCM"},
         {"52", "20260722-03:52:27.465"},
         {"56", "CLIENT"},
         {"268", "2"},
         {"279", "1"},
         {"269", "0"},
         {"55", "EUR/USD"},
         {"270", "1.08280"},
         {"271", "0"},
         {"272", "20260722"},
         {"273", "03:52:27.464"},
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
         {"17", "EX789"},
         {"39", "2"},
         {"150", "F"},
         {"55", "EUR/USD"},
         {"54", "1"},
         {"38", "1000"},
         {"44", "1.08280"},
         {"32", "1000"},
         {"31", "1.08280"},
         {"14", "1000"},
         {"6", "1.08280"},
         {"151", "0"}
       ])}
    ]
  end

  def run do
    {spec_name, _} =
      FixAlchemy.Parser.init(
        spec_file: Path.join([File.cwd!(), "examples", "specs", "FIX44.xml"]) |> Path.expand()
      )

    IO.puts("=== Pipeline stages (#{@iterations} iterations, ns/call) ===\n")

    header = String.pad_trailing("message", 28)

    IO.puts(
      "#{header}  frame   +msg_type  +full_decode  bytes"
    )

    Enum.each(samples(), fn {label, msg} ->
      frame_ns = time(fn -> FixAlchemy.Parser.parse(msg) end)
      type_ns = time(fn -> FixAlchemy.Parser.extract_msg_type(msg) end)
      decode_ns = time(fn -> FixAlchemy.Parser.process_message(msg, spec_name) end)

      IO.puts(
        "#{String.pad_trailing(label, 28)}  " <>
          "#{pad(frame_ns)}  #{pad(frame_ns + type_ns)}     #{pad(frame_ns + decode_ns)}    #{byte_size(msg)}"
      )
    end)

    IO.puts("\n=== Realistic MD receive path (frame + route + X handler reduce) ===\n")
    {_label, x_msg} = samples() |> Enum.find(fn {label, _} -> label =~ "MDIncremental" end)

    md_path_ns =
      time(fn ->
        {_buffer, [raw]} = FixAlchemy.Parser.parse(x_msg)
        _type = FixAlchemy.Parser.extract_msg_type(raw)
        FixAlchemy.Parser.split_fields(raw)
      end)

    mps = round(1_000_000_000 / md_path_ns)

    IO.puts(
      "MD tick (no struct decode): #{Float.round(md_path_ns, 1)} ns/call  ~#{mps} msg/s single core"
    )
  end

  defp time(fun) do
    {us, _} = :timer.tc(fn -> for _ <- 1..@iterations, do: fun.() end)
    us * 1000 / @iterations
  end

  defp pad(ns), do: String.pad_leading("#{Float.round(ns, 0) |> trunc()}", 5)
end

PipelineBench.run()
