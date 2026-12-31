defmodule Mix.Tasks.Record do
  @moduledoc """
  Receive-only serial recording (standalone recorder project).

  Bench only until G04 is approved: keep the DB9 disconnected from the CNC.
  See `ScmRecorder.CLI` for options and `recorder/README.md` for the safety
  and custody rules.
  """
  use Mix.Task

  @shortdoc "Receive-only serial recording (bench only until G04 approval)"

  @impl true
  def run(args) do
    Mix.Task.run("app.start")
    ScmRecorder.CLI.main(args)
  end
end
