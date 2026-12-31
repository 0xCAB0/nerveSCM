defmodule ScmRecorder.MixProject do
  use Mix.Project

  def project do
    [
      app: :scm_recorder,
      version: "0.1.0",
      elixir: "~> 1.17",
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      elixirc_paths: elixirc_paths(Mix.env()),
      description: "Standalone receive-only serial recorder (bench/field tool, outside app/)"
    ]
  end

  def application do
    [extra_applications: [:logger, :crypto]]
  end

  # The replay application (app/) keeps its reviewed dependency set and its
  # no-transport architecture. This standalone project carries the one
  # concrete, owner-directed need (D36): a receive-only serial transport.
  defp deps do
    [{:circuits_uart, "~> 1.7"}]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support", "bench"]
  defp elixirc_paths(_), do: ["lib"]
end
