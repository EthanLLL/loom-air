defmodule Air.Gw do
  @moduledoc """
  infer-gw: `warm/1`, `status/1` and `speak/5`, which streams `/v1/audio/speech` as raw PCM (24 kHz s16le
  mono) into a callback. Each takes the gateway's model id (a tenant's `tts_model`, see `Air.Config.tts_model/1`).
  The gateway holds a request while a worker boots; callers check `status/1` first.
  """
  @sample_rate 24_000
  def sample_rate, do: @sample_rate

  defp url(path), do: Air.Config.get(:gw_url) <> path

  defp headers do
    key = :persistent_term.get({__MODULE__, :key}, nil) ||
      (k = Air.Config.get(:gw_key_file) |> File.read!() |> String.trim(); :persistent_term.put({__MODULE__, :key}, k); k)

    [{"authorization", "Bearer " <> key}, {"content-type", "application/json"}]
  end

  def warm(model) do
    Finch.build(:post, url("/gw/warm"), headers(), Jason.encode!(%{model: model}))
    |> Finch.request(Air.Finch, receive_timeout: 10_000)
    |> case do
      {:ok, %{status: 200}} -> :ok
      other -> {:error, inspect(other)}
    end
  end

  @doc "`%{state: :ready | :warming | :booting | :launching | :off, up_s: n}` or `{:error, _}`."
  def status(model) do
    case Finch.build(:get, url("/gw/status?model=" <> URI.encode_www_form(model)), headers()) |> Finch.request(Air.Finch, receive_timeout: 5_000) do
      {:ok, %{status: 200, body: b}} -> {:ok, summarize(Jason.decode!(b))}
      other -> {:error, inspect(other)}
    end
  end

  defp summarize(%{"workers" => ws} = s) do
    states = Enum.map(ws, & &1["state"])
    up = ws |> Enum.map(&(&1["up_s"] || 0)) |> Enum.max(fn -> 0 end)

    state =
      cond do
        "ready" in states -> :ready
        "warming" in states -> :warming
        states != [] -> :booting
        (s["launching"] || 0) > 0 or s["launching"] == true -> :launching
        true -> :off
      end

    %{state: state, up_s: up}
  end

  @doc "Streams speech for `text`; `sink.(pcm_binary)` per chunk. Returns :ok or {:error, _}."
  def speak(model, text, voice, temperature, sink) do
    body = %{
      model: model, input: one_line(text), voice: voice, response_format: "pcm", stream: true, stream_format: "audio",
      extra_params: %{temperature: temperature}
    }

    req = Finch.build(:post, url("/v1/audio/speech"), headers(), Jason.encode!(body))

    Finch.stream(req, Air.Finch, {nil, ""}, fn
      {:status, s}, {_, rest} -> {s, rest}
      {:headers, _}, acc -> acc
      {:data, d}, {200, rest} ->
        # Keep chunks on whole samples.
        bin = rest <> d
        n = byte_size(bin) - rem(byte_size(bin), 2)
        if n > 0, do: sink.(binary_part(bin, 0, n))
        {200, binary_part(bin, n, byte_size(bin) - n)}
      {:data, d}, {s, rest} -> {s, rest <> d}
      _, acc -> acc
    end, receive_timeout: 120_000)
    |> case do
      {:ok, {200, _}} -> :ok
      {:ok, {s, err}} -> {:error, "gw #{s}: #{String.slice(err, 0, 200)}"}
      {:error, e, _} -> {:error, inspect(e)}
      {:error, e} -> {:error, inspect(e)}
    end
  end

  # The TTS reads only one paragraph of a text with line breaks, so join the lines, ending each with a full
  # stop unless it already ends in punctuation.
  @doc false
  def one_line(text) do
    text
    |> String.split(~r/\s*\n\s*/u, trim: true)
    |> Enum.reduce("", fn
      line, "" -> line
      line, acc -> if String.match?(acc, ~r/[[:punct:]。！？，、；：…]$/u), do: acc <> line, else: acc <> "。" <> line
    end)
  end
end
