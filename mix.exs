defmodule FixAlchemy.MixProject do
  use Mix.Project

  @version "0.1.0"
  @source_url "https://github.com/yourusername/fix_alchemy"

  def project do
    [
      app: :fix_alchemy,
      version: @version,
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      description: description(),
      package: package(),
      docs: docs(),
      name: "FIXAlchemy",
      source_url: @source_url
    ]
  end

  def application do
    [
      extra_applications: [:logger, :xmerl, :inets, :ssl, :public_key],
      mod: {FixAlchemy.Application, []}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:duckdbex, "~> 0.3", optional: true},
      {:fxlite_alchemy, path: "../fxlite_alchemy", optional: true},
      {:ex_doc, "~> 0.34", only: :dev, runtime: false}
    ]
  end

  defp description do
    """
    High-performance FIX protocol engine for Elixir.
    ETS-based parser with GenServer client for trading platform integration.
    """
  end

  defp package do
    [
      name: "fix_alchemy",
      files: ~w(lib .formatter.exs mix.exs README.md LICENSE),
      licenses: ["MIT"],
      links: %{
        "GitHub" => @source_url
      }
    ]
  end

  defp docs do
    [
      main: "FixAlchemy",
      extras: ["README.md"]
    ]
  end
end
