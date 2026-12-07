defmodule ParserBench do
  @moduledoc false

  @soh <<1>>

  defp build_fix_message(msg_type, fields) do
    body =
      ([{"35", msg_type}] ++ fields)
      |> Enum.map(fn {tag, value} -> "#{tag}=#{value}" end)
      |> Enum.join(@soh)

    body = body <> @soh
    body_length = byte_size(body)

    full_msg = "8=FIX.4.4#{@soh}9=#{body_length}#{@soh}#{body}"
    checksum = FixAlchemy.Parser.calculate_checksum(full_msg)
    full_msg <> "10=#{checksum}#{@soh}"
  end

  def run do
    FixAlchemy.Parser.init(spec_file: Path.join([File.cwd!(), "examples", "specs", "FIX44.xml"]) |> Path.expand())

    small_msg = build_fix_message("A", [{"49", "SENDER"}, {"56", "TARGET"}])

    medium_msg = build_fix_message("X", [
      {"34", "123"},
      {"49", "FXCM"},
      {"50", "J10R9"},
      {"52", "20240709-03:52:27.465"},
      {"56", "MD_prodtest_j10r9_client1"},
      {"268", "2"},
      {"279", "1"},
      {"269", "0"},
      {"55", "EUR/USD"},
      {"270", "1.08280"},
      {"271", "0"},
      {"272", "20240709"},
      {"273", "03:52:27.464"},
      {"276", "A"},
      {"299", "FXCM-EURUSD-1807406"},
      {"537", "1"}
    ])

    burst_3 = String.duplicate(medium_msg, 3)
    burst_10 = String.duplicate(medium_msg, 10)

    iterations = 100_000

    IO.puts("=== Parser Benchmark (#{iterations} iterations each) ===\n")

    scenarios = [
      {"Small message (Logon)", small_msg},
      {"Medium message (MarketData)", medium_msg},
      {"3-message burst", burst_3},
      {"10-message burst", burst_10}
    ]

    Enum.each(scenarios, fn {label, data} ->
      {time_us, _} = :timer.tc(fn ->
        for _ <- 1..iterations, do: FixAlchemy.Parser.parse(data)
      end)

      avg_ns = time_us * 1000 / iterations
      IO.puts("#{label}: #{Float.round(avg_ns, 1)} ns/call (#{Float.round(time_us / 1_000, 1)} ms total)")
    end)

    IO.puts("\n=== Single-Clause Scan Variant ===\n")

    Enum.each(scenarios, fn {label, data} ->
      {time_us, _} = :timer.tc(fn ->
        for _ <- 1..iterations, do: ParserScanVariant.parse(data)
      end)

      avg_ns = time_us * 1000 / iterations
      IO.puts("#{label}: #{Float.round(avg_ns, 1)} ns/call (#{Float.round(time_us / 1_000, 1)} ms total)")
    end)

    IO.puts("\n=== Checksum Benchmark (#{iterations} iterations) ===\n")

    test_msg = "8=FIX.4.4#{@soh}9=301#{@soh}35=X#{@soh}34=9#{@soh}49=FXCM#{@soh}55=EUR/USD#{@soh}270=1.08280#{@soh}"

    {time_charlist, _} = :timer.tc(fn ->
      for _ <- 1..iterations, do: FixAlchemy.Parser.calculate_checksum(test_msg)
    end)

    {time_binary, _} = :timer.tc(fn ->
      for _ <- 1..iterations do
        sum = for <<byte <- test_msg>>, reduce: 0 do acc -> acc + byte end
        String.pad_leading(Integer.to_string(rem(sum, 256)), 3, "0")
      end
    end)

    IO.puts("Charlist (current):  #{Float.round(time_charlist * 1000 / iterations, 1)} ns/call")
    IO.puts("Binary fold:         #{Float.round(time_binary * 1000 / iterations, 1)} ns/call")

    IO.puts("\n=== extract_msg_type vs process_message (#{iterations} iterations) ===\n")

    {spec_name, _} = FixAlchemy.Parser.init(spec_file: Path.join([File.cwd!(), "examples", "specs", "FIX44.xml"]) |> Path.expand())

    {time_extract, _} = :timer.tc(fn ->
      for _ <- 1..iterations, do: FixAlchemy.Parser.extract_msg_type(medium_msg)
    end)

    {time_full, _} = :timer.tc(fn ->
      for _ <- 1..iterations, do: FixAlchemy.Parser.process_message(medium_msg, spec_name)
    end)

    IO.puts("extract_msg_type:    #{Float.round(time_extract * 1000 / iterations, 1)} ns/call")
    IO.puts("process_message:     #{Float.round(time_full * 1000 / iterations, 1)} ns/call")
    IO.puts("Speedup:             #{Float.round(time_full / max(time_extract, 1), 1)}x for routing-only path")
  end
end

defmodule ParserScanVariant do
  @moduledoc false

  @soh <<1>>

  def parse(data) do
    extract_messages(data, [])
  end

  defp extract_messages(data, acc) do
    case parse_one(data) do
      {:ok, message, remaining} ->
        extract_messages(remaining, [message | acc])

      {:incomplete, buffer} ->
        {buffer, Enum.reverse(acc)}

      {:error, _reason} ->
        {data, Enum.reverse(acc)}
    end
  end

  defp parse_one(<<"8=FIX.", _v::binary-size(3), @soh, "9=", rest::binary>> = data) do
    case :binary.match(rest, @soh) do
      {pos, 1} when pos <= 5 ->
        <<len_bin::binary-size(pos), @soh, body_rest::binary>> = rest
        extract_message_body(String.to_integer(len_bin), body_rest, data)

      _ ->
        {:incomplete, data}
    end
  end

  defp parse_one(<<"8=FIX.", rest::binary>> = data) when byte_size(rest) >= 8 do
    pattern = <<@soh, "9=">>
    case :binary.match(rest, pattern) do
      {pos, len} when pos <= 10 ->
        skip_bytes = pos + len
        <<_skip::binary-size(skip_bytes), length_field::binary>> = rest
        case :binary.match(length_field, @soh) do
          {lpos, 1} when lpos <= 5 ->
            <<len_bin::binary-size(lpos), @soh, body_rest::binary>> = length_field
            extract_message_body(String.to_integer(len_bin), body_rest, data)
          _ ->
            {:incomplete, data}
        end
      _ ->
        {:incomplete, data}
    end
  end

  defp parse_one(data) when byte_size(data) < 12 do
    {:incomplete, data}
  end

  defp parse_one(data) do
    case :binary.match(data, "8=FIX.") do
      {pos, _len} when pos > 0 ->
        <<_junk::binary-size(pos), rest::binary>> = data
        parse_one(rest)

      {0, _len} ->
        {:error, :invalid_fix_header}

      :nomatch ->
        {:incomplete, data}
    end
  end

  defp extract_message_body(body_length, rest, original_data) do
    total_needed = body_length + 7

    if byte_size(rest) >= total_needed do
      <<body_and_checksum::binary-size(total_needed), remaining::binary>> = rest

      <<"8=", fix_version::binary>> = original_data
      [version_str, _] = :binary.split(fix_version, @soh)

      len_str = Integer.to_string(body_length)
      complete_message = "8=#{version_str}#{@soh}9=#{len_str}#{@soh}#{body_and_checksum}"

      {:ok, complete_message, remaining}
    else
      {:incomplete, original_data}
    end
  end
end

ParserBench.run()
