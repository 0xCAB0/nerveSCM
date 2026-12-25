defmodule ScmRecordWeb.Layouts do
  @moduledoc """
  Layouts for the local replay-only viewer. Plain HEEx, no asset pipeline.
  """
  use Phoenix.Component

  embed_templates("templates/layout/*")
end
