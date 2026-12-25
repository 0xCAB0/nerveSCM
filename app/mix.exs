defmodule ScmRecord.MixProject do
  use Mix.Project

  def project do
    [
      app: :scm_record,
      version: "0.1.0",
      elixir: "~> 1.19",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  # Run "mix help compile.app" to learn about applications.
  # The supervision tree is empty on purpose: this sprint is a pure offline
  # replay/decode library. No process opens devices, ports or sockets.
  def application do
    [
      extra_applications: [:logger],
      mod: {ScmRecord.Application, []}
    ]
  end

  # Zero dependencies by decision (docs/decisions.md). Fixture JSON is parsed
  # with the Erlang/OTP 28 stdlib :json module, so no Hex package is needed.
  defp deps do
    []
  end
end
