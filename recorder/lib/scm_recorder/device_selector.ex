defmodule ScmRecorder.DeviceSelector do
  @moduledoc """
  Selects the recording device **by FTDI serial number**, never by a
  `ttyUSB*` name alone (enumeration order is not identity).

  Zero matches or more than one match fails closed; the recorder never
  guesses a device. Manufacturer/vendor/product, when supplied in the
  expected identity, must also match.
  """

  @doc """
  `devices` is the map returned by a transport's `enumerate/0`.
  `expected` must carry `:serial_number`; optional `:manufacturer`,
  `:vendor_id`, `:product_id` tighten the match.
  """
  def select(devices, expected) when is_map(devices) and is_map(expected) do
    case Map.get(expected, :serial_number) do
      serial when is_binary(serial) and serial != "" ->
        matches =
          for {name, info} <- devices, is_map(info), matches?(info, serial, expected), do: name

        case matches do
          [name] -> {:ok, name}
          [] -> {:error, {:no_device_with_serial, serial}}
          many -> {:error, {:ambiguous_devices, Enum.sort(many)}}
        end

      _ ->
        {:error, :serial_number_required}
    end
  end

  defp matches?(info, serial, expected) do
    Map.get(info, :serial_number) == serial and
      optional_match(info, expected, :manufacturer) and
      optional_match(info, expected, :vendor_id) and
      optional_match(info, expected, :product_id)
  end

  defp optional_match(info, expected, key) do
    case Map.get(expected, key) do
      nil -> true
      value -> Map.get(info, key) == value
    end
  end
end
