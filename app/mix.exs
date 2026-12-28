defmodule ScmRecord.MixProject do
  use Mix.Project

  def project do
    [
      app: :scm_record,
      version: "0.3.0",
      elixir: "~> 1.19",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      deps: deps(),
      aliases: aliases()
    ]
  end

  def cli do
    [preferred_envs: [regression: :test]]
  end

  # One offline synthetic-regression command (Sprint 3A review item):
  # formatting, warning-free compilation and the full deterministic suite.
  # No network, device or browser is involved.
  defp aliases do
    [
      regression: ["format --check-formatted", "compile --warnings-as-errors", "test"]
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  #
  # The supervision tree is deliberately small: the protocol engine is pure,
  # the Observer owns replay sessions (replay only, no transports) and the
  # Phoenix endpoint is a local, offline viewer. Nothing here opens a serial
  # port or speaks to any machine.
  def application do
    [
      extra_applications: [:logger, :runtime_tools],
      mod: {ScmRecord.Application, []}
    ]
  end

  # Sprint 1 kept zero dependencies by decision. Sprint 2 (reviewed as
  # phase 2 in the README roadmap) introduces exactly the local web viewer:
  # Phoenix + LiveView with the pure-Elixir Bandit adapter, and Jason for
  # plug/endpoint encoding. There is deliberately NO asset pipeline
  # (no esbuild, no node, no tailwind): LiveView's shipped JavaScript is
  # served directly in development, so no build tooling is required on the
  # Nix side either. No database, no serial/UART/Nerves packages.
  defp deps do
    [
      {:phoenix, "~> 1.8"},
      {:phoenix_live_view, "~> 1.0"},
      {:jason, "~> 1.4"},
      {:bandit, "~> 1.0"},
      # Test-only DOM parser required by Phoenix.LiveViewTest (no runtime use).
      {:lazy_html, ">= 0.1.0", only: :test}
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]
end
