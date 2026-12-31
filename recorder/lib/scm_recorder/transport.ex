defmodule ScmRecorder.Transport do
  @moduledoc """
  Receive-only transport behaviour.

  There is deliberately **no write/send/transmit callback**. A transport
  implementation may enumerate devices, open one named device, read bytes
  and close. Anything that can transmit does not belong behind this
  behaviour (the bench transmitter is a separate script).
  """

  @callback enumerate() :: %{optional(String.t()) => map()}
  @callback open(name :: String.t(), opts :: keyword()) :: {:ok, term()} | {:error, term()}
  @callback read(handle :: term(), timeout_ms :: non_neg_integer()) ::
              {:ok, binary()} | :timeout | {:error, term()}
  @callback close(handle :: term()) :: :ok
end
