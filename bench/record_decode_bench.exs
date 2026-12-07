defmodule RecordDecodeBench do
  @moduledoc false
  require Record
  alias FixAlchemy.Parser

  Record.defrecord(:exec_report, [
    :cl_ord_id, :order_id, :exec_id, :ord_status, :exec_type, :symbol,
    :side, :order_qty, :price, :last_qty, :last_px, :cum_qty, :avg_px, :leaves_qty
  ])

  @soh <<1>>
  @iter 200_000

  defp raw do
    body =
      [{"35","8"},{"34","45"},{"49","FXCM"},{"56","CLIENT"},{"37","ORD123"},{"11","CL456"},
       {"17","EX789"},{"39","2"},{"150","F"},{"55","EUR/USD"},{"54","1"},{"38","1000"},
       {"44","1.08280"},{"32","1000"},{"31","1.08280"},{"14","1000"},{"6","1.08280"},{"151","0"}]
      |> Enum.map(fn {t,v} -> "#{t}=#{v}" end)
      |> Enum.join(@soh)
    body = body <> @soh
    framed = "8=FIX.4.4#{@soh}9=#{byte_size(body)}#{@soh}#{body}"
    framed <> "10=#{Parser.calculate_checksum(framed)}#{@soh}"
  end

  defp via_map(raw, spec), do: Parser.process_message(raw, spec)

  defp via_record_build(raw) do
    v = raw |> Parser.split_fields() |> Map.new()
    exec_report(
      cl_ord_id: Map.get(v,"11"), order_id: Map.get(v,"37"), exec_id: Map.get(v,"17"),
      ord_status: Map.get(v,"39"), exec_type: Map.get(v,"150"), symbol: Map.get(v,"55"),
      side: Map.get(v,"54"), order_qty: Map.get(v,"38"), price: Map.get(v,"44"),
      last_qty: Map.get(v,"32"), last_px: Map.get(v,"31"), cum_qty: Map.get(v,"14"),
      avg_px: Map.get(v,"6"), leaves_qty: Map.get(v,"151"))
  end

  defp via_record_1pass(raw) do
    raw |> Parser.split_fields() |> Enum.reduce(exec_report(), fn
      {"11",v}, r -> exec_report(r, cl_ord_id: v)
      {"37",v}, r -> exec_report(r, order_id: v)
      {"17",v}, r -> exec_report(r, exec_id: v)
      {"39",v}, r -> exec_report(r, ord_status: v)
      {"150",v}, r -> exec_report(r, exec_type: v)
      {"55",v}, r -> exec_report(r, symbol: v)
      {"54",v}, r -> exec_report(r, side: v)
      {"38",v}, r -> exec_report(r, order_qty: v)
      {"44",v}, r -> exec_report(r, price: v)
      {"32",v}, r -> exec_report(r, last_qty: v)
      {"31",v}, r -> exec_report(r, last_px: v)
      {"14",v}, r -> exec_report(r, cum_qty: v)
      {"6",v}, r -> exec_report(r, avg_px: v)
      {"151",v}, r -> exec_report(r, leaves_qty: v)
      _, r -> r
    end)
  end

  defp via_maplit(raw) do
    v = raw |> Parser.split_fields() |> Map.new()
    %{cl_ord_id: Map.get(v,"11"), order_id: Map.get(v,"37"), exec_id: Map.get(v,"17"),
      ord_status: Map.get(v,"39"), exec_type: Map.get(v,"150"), symbol: Map.get(v,"55"),
      side: Map.get(v,"54"), order_qty: Map.get(v,"38"), price: Map.get(v,"44"),
      last_qty: Map.get(v,"32"), last_px: Map.get(v,"31"), cum_qty: Map.get(v,"14"),
      avg_px: Map.get(v,"6"), leaves_qty: Map.get(v,"151")}
  end

  def run do
    {spec, _} = Parser.init(spec_file: Path.join([File.cwd!(),"examples","specs","FIX44.xml"]) |> Path.expand())
    r = raw()
    IO.inspect(exec_report(via_record_build(r), :ord_status), label: "record ord_status")
    IO.puts("\nDecode ExecutionReport from framed raw (#{@iter} iters). msg/s = per core.\n")
    show("current map (process_message)", fn -> via_map(r, spec) end)
    show("record build-once", fn -> via_record_build(r) end)
    show("record single-pass reduce", fn -> via_record_1pass(r) end)
    show("fixed map literal build-once", fn -> via_maplit(r) end)
    IO.puts("\nreference (frame+decode, earlier): max_lapshin ExecReport 657k, X 501k; QuickFIX C++ 1.9M")
  end

  defp show(label, fun) do
    {us,_} = :timer.tc(fn -> for _ <- 1..@iter, do: fun.() end)
    ns = us*1000/@iter
    mps = round(1_000_000_000/ns)
    mps_s = if mps >= 1_000_000, do: "#{Float.round(mps/1_000_000,2)}M", else: "#{round(mps/1000)}k"
    IO.puts("#{String.pad_trailing(label,32)} #{Float.round(ns,0)|>trunc()} ns   #{mps_s}")
  end
end
RecordDecodeBench.run()

defmodule RecordDecodeBench2 do
  @moduledoc false
  alias FixAlchemy.Parser
  @soh <<1>>
  @iter 200_000
  @template %{cl_ord_id: nil, order_id: nil, exec_id: nil, ord_status: nil, exec_type: nil,
    symbol: nil, side: nil, order_qty: nil, price: nil, last_qty: nil, last_px: nil,
    cum_qty: nil, avg_px: nil, leaves_qty: nil}

  defp raw do
    body = [{"35","8"},{"34","45"},{"49","FXCM"},{"56","CLIENT"},{"37","ORD123"},{"11","CL456"},
      {"17","EX789"},{"39","2"},{"150","F"},{"55","EUR/USD"},{"54","1"},{"38","1000"},
      {"44","1.08280"},{"32","1000"},{"31","1.08280"},{"14","1000"},{"6","1.08280"},{"151","0"}]
      |> Enum.map(fn {t,v} -> "#{t}=#{v}" end) |> Enum.join(@soh)
    body = body <> @soh
    f = "8=FIX.4.4#{@soh}9=#{byte_size(body)}#{@soh}#{body}"
    f <> "10=#{Parser.calculate_checksum(f)}#{@soh}"
  end

  defp via_map_1pass(raw) do
    raw |> Parser.split_fields() |> Enum.reduce(@template, fn
      {"11",v}, a -> %{a | cl_ord_id: v}
      {"37",v}, a -> %{a | order_id: v}
      {"17",v}, a -> %{a | exec_id: v}
      {"39",v}, a -> %{a | ord_status: v}
      {"150",v}, a -> %{a | exec_type: v}
      {"55",v}, a -> %{a | symbol: v}
      {"54",v}, a -> %{a | side: v}
      {"38",v}, a -> %{a | order_qty: v}
      {"44",v}, a -> %{a | price: v}
      {"32",v}, a -> %{a | last_qty: v}
      {"31",v}, a -> %{a | last_px: v}
      {"14",v}, a -> %{a | cum_qty: v}
      {"6",v}, a -> %{a | avg_px: v}
      {"151",v}, a -> %{a | leaves_qty: v}
      _, a -> a
    end)
  end

  def run do
    r = raw()
    {us,_} = :timer.tc(fn -> for _ <- 1..@iter, do: via_map_1pass(r) end)
    ns = us*1000/@iter
    IO.puts("map single-pass (update path)    #{Float.round(ns,0)|>trunc()} ns   #{round(1_000_000_000/ns/1000)}k")
  end
end
RecordDecodeBench2.run()
