# Console client for the educational auction server.
# Usage: elixir client.exs [host] [port]
# Commands: CREATE_LOT id min_bid deadline_sec | BID id bidder amount request_id | STATUS id | LIST
host = Enum.at(System.argv(), 0, "127.0.0.1") |> String.to_charlist()
port = case Integer.parse(Enum.at(System.argv(), 1, "5000")) do
  {value, ""} when value > 0 and value <= 65535 -> value
  _ -> raise ArgumentError, "Invalid TCP port"
end

{:ok, socket} = :gen_tcp.connect(host, port, [:binary, packet: :line, active: false])
IO.puts("Connected to auction server. Type commands or QUIT to leave.")

read_more = fn socket ->
  # The LIST response is multiline and has no end marker in the base protocol.
  # Read subsequent lines until a brief idle timeout.
  continue = fn continue ->
    case :gen_tcp.recv(socket, 0, 150) do
      {:ok, line} -> IO.write(line); continue.(continue)
      {:error, :timeout} -> :ok
      {:error, :closed} -> :ok
    end
  end
  continue.(continue)
end

try do
  Stream.repeatedly(fn -> IO.gets("> ") end)
  |> Enum.reduce_while(:ok, fn
    nil, _ -> {:halt, :ok}
    line, _ ->
      command = String.trim(line)
      cond do
        command == "" -> {:cont, :ok}
        String.upcase(command) == "QUIT" -> {:halt, :ok}
        true ->
          :ok = :gen_tcp.send(socket, command <> "\n")
          case :gen_tcp.recv(socket, 0, 5000) do
            {:ok, response} ->
              IO.write(response)
              if String.upcase(command) == "LIST" and String.trim(response) == "LOTS", do: read_more.(socket)
              {:cont, :ok}
            {:error, reason} ->
              IO.puts("Connection error: #{inspect(reason)}")
              {:halt, :error}
          end
      end
  end)
after
  :gen_tcp.close(socket)
end
