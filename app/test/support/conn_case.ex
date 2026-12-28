defmodule ScmRecordWeb.ConnCase do
  @moduledoc """
  Conn and LiveView test helpers for the local replay-only viewer.

  The test endpoint runs in-process with `server: false` (config/test.exs):
  no listener and no network access are involved. Web tests run serially
  (`async: false`) because fixture sessions are named globally in the
  supervised registry; each test starts from a clean session set.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      import Plug.Conn
      import Phoenix.ConnTest
      import Phoenix.LiveViewTest
      import ScmRecordWeb.ConnCase

      @endpoint ScmRecordWeb.Endpoint
    end
  end

  setup do
    for id <- ScmRecord.Observer.session_ids() do
      ScmRecord.Observer.stop_session(id)
    end

    :ok
  end
end
