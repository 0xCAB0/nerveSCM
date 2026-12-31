defmodule ScmRecorder.DeviceSelectorTest do
  use ExUnit.Case, async: true

  alias ScmRecorder.DeviceSelector

  @waveshare %{
    description: "FT232R USB UART",
    manufacturer: "FTDI",
    serial_number: "BG00Y1S3",
    vendor_id: 1027,
    product_id: 24577
  }

  test "selects by serial number, not by tty name order" do
    devices = %{
      "ttyUSB0" => %{@waveshare | serial_number: "OTHER999"},
      "ttyUSB1" => @waveshare
    }

    assert {:ok, "ttyUSB1"} =
             DeviceSelector.select(devices, %{serial_number: "BG00Y1S3"})
  end

  test "no matching serial fails closed" do
    assert {:error, {:no_device_with_serial, "BG00Y1S3"}} =
             DeviceSelector.select(%{"ttyUSB0" => %{@waveshare | serial_number: "X"}}, %{
               serial_number: "BG00Y1S3"
             })
  end

  test "a name alone is never identity" do
    assert {:error, {:no_device_with_serial, "BG00Y1S3"}} =
             DeviceSelector.select(%{"ttyUSB0" => %{}}, %{serial_number: "BG00Y1S3"})
  end

  test "two devices with the same serial are ambiguous, never guessed" do
    devices = %{"ttyUSB0" => @waveshare, "ttyUSB1" => @waveshare}

    assert {:error, {:ambiguous_devices, ["ttyUSB0", "ttyUSB1"]}} =
             DeviceSelector.select(devices, %{serial_number: "BG00Y1S3"})
  end

  test "missing serial in the expected identity is rejected" do
    assert {:error, :serial_number_required} = DeviceSelector.select(%{}, %{})
    assert {:error, :serial_number_required} = DeviceSelector.select(%{}, %{serial_number: ""})
  end

  test "manufacturer and vendor/product tighten the match" do
    expected = %{
      serial_number: "BG00Y1S3",
      manufacturer: "FTDI",
      vendor_id: 1027,
      product_id: 24577
    }

    assert {:ok, "ttyUSB0"} = DeviceSelector.select(%{"ttyUSB0" => @waveshare}, expected)

    assert {:error, {:no_device_with_serial, "BG00Y1S3"}} =
             DeviceSelector.select(
               %{"ttyUSB0" => %{@waveshare | manufacturer: "Clone"}},
               expected
             )

    assert {:error, {:no_device_with_serial, "BG00Y1S3"}} =
             DeviceSelector.select(%{"ttyUSB0" => %{@waveshare | product_id: 1}}, expected)
  end
end
