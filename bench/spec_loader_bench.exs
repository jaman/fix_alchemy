defmodule SpecLoaderBench do
  @moduledoc false

  @spec_file Path.join([File.cwd!(), "examples", "specs", "FIX44.xml"]) |> Path.expand()

  def run do
    iterations = 100

    IO.puts("=== SpecLoader vs SpecParser Benchmark (#{iterations} iterations) ===")
    IO.puts("Spec file: #{@spec_file}\n")

    {time_loader, _} = :timer.tc(fn ->
      for _ <- 1..iterations, do: FixAlchemy.SpecLoader.load_spec(@spec_file)
    end)

    {time_parser, _} = :timer.tc(fn ->
      for _ <- 1..iterations, do: FixAlchemy.SpecParser.parse_spec_file(@spec_file)
    end)

    loader_avg_ms = time_loader / iterations / 1_000
    parser_avg_ms = time_parser / iterations / 1_000

    IO.puts("SpecLoader (regex):   #{Float.round(loader_avg_ms, 2)} ms/call")
    IO.puts("SpecParser (xmerl):   #{Float.round(parser_avg_ms, 2)} ms/call")
    IO.puts("")

    ratio = if loader_avg_ms > 0, do: parser_avg_ms / loader_avg_ms, else: 0
    IO.puts("Ratio (parser/loader): #{Float.round(ratio, 1)}x")

    IO.puts("\n--- Output comparison ---")

    loader_result = FixAlchemy.SpecLoader.load_spec(@spec_file)
    {:ok, parser_result} = FixAlchemy.SpecParser.parse_spec_file(@spec_file)

    loader_field_count = map_size(loader_result)

    parser_field_count = map_size(parser_result.fields)
    parser_msg_count = map_size(parser_result.message_types)
    parser_comp_count = map_size(parser_result.components)

    IO.puts("SpecLoader: #{loader_field_count} fields (name->tag only)")
    IO.puts("SpecParser: #{parser_field_count} fields, #{parser_msg_count} message types, #{parser_comp_count} components")
    IO.puts("SpecParser extracts: fields + message types + components + enums + structure")
  end
end

SpecLoaderBench.run()
