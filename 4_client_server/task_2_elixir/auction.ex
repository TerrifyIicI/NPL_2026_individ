defmodule AuctionServer do
  use GenServer

  # Client API

  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, opts)
  end

  def create_lot(server, lot_id, min_bid, deadline_sec) do
    GenServer.call(server, {:create_lot, lot_id, min_bid, deadline_sec})
  end

  def bid(server, lot_id, client_id, amount, request_id) do
    GenServer.call(server, {:bid, lot_id, client_id, amount, request_id})
  end

  def status(server, lot_id) do
    GenServer.call(server, {:status, lot_id})
  end

  def list(server) do
    GenServer.call(server, :list)
  end

  # Server callbacks

  @impl true
  def init(:ok) do
    {:ok, %{lots: %{}, requests: %{}}}
  end

  @impl true
  def handle_call({:create_lot, lot_id, min_bid, deadline_sec}, _from, state) do
    if Map.has_key?(state.lots, lot_id) do
      {:reply, {:error, "LOT_EXISTS"}, state}
    else
      deadline_time = System.system_time(:second) + deadline_sec

      lot = %{
        min_bid: min_bid,
        current_bid: 0,
        winner_id: nil,
        deadline: deadline_time,
        status: :open
      }

      # Schedule deadline check
      Process.send_after(self(), {:check_deadline, lot_id}, deadline_sec * 1000)

      new_lots = Map.put(state.lots, lot_id, lot)
      new_state = %{state | lots: new_lots}

      {:reply, {:ok, lot_id}, new_state}
    end
  end

  @impl true
  def handle_call({:bid, lot_id, client_id, amount, request_id}, _from, state) do
    # Check for duplicate request
    if Map.has_key?(state.requests, request_id) do
      result = Map.get(state.requests, request_id)
      {:reply, {:duplicate, result}, state}
    else
      case Map.get(state.lots, lot_id) do
        nil ->
          result = {:error, "LOT_NOT_FOUND"}
          new_requests = Map.put(state.requests, request_id, result)
          {:reply, result, %{state | requests: new_requests}}

        lot ->
          current_time = System.system_time(:second)

          cond do
            lot.status == :closed ->
              result = {:error, "LOT_CLOSED"}
              new_requests = Map.put(state.requests, request_id, result)
              {:reply, result, %{state | requests: new_requests}}

            current_time > lot.deadline ->
              # Close the lot
              closed_lot = %{lot | status: :closed}
              new_lots = Map.put(state.lots, lot_id, closed_lot)
              result = {:error, "DEADLINE_PASSED"}
              new_requests = Map.put(state.requests, request_id, result)
              {:reply, result, %{lots: new_lots, requests: new_requests}}

            amount < lot.min_bid ->
              result = {:error, "BID_TOO_LOW"}
              new_requests = Map.put(state.requests, request_id, result)
              {:reply, result, %{state | requests: new_requests}}

            amount <= lot.current_bid ->
              result = {:error, "BID_NOT_HIGHER"}
              new_requests = Map.put(state.requests, request_id, result)
              {:reply, result, %{state | requests: new_requests}}

            true ->
              updated_lot = %{lot | current_bid: amount, winner_id: client_id}
              new_lots = Map.put(state.lots, lot_id, updated_lot)
              result = :ok
              new_requests = Map.put(state.requests, request_id, result)
              {:reply, result, %{lots: new_lots, requests: new_requests}}
          end
      end
    end
  end

  @impl true
  def handle_call({:status, lot_id}, _from, state) do
    case Map.get(state.lots, lot_id) do
      nil ->
        {:reply, {:error, "LOT_NOT_FOUND"}, state}

      lot ->
        current_time = System.system_time(:second)
        actual_status = if current_time > lot.deadline and lot.status == :open, do: :closed, else: lot.status

        {:reply, {:ok, lot_id, actual_status, lot.winner_id, lot.current_bid}, state}
    end
  end

  @impl true
  def handle_call(:list, _from, state) do
    lots_list = Enum.map(state.lots, fn {lot_id, lot} ->
      current_time = System.system_time(:second)
      actual_status = if current_time > lot.deadline and lot.status == :open, do: :closed, else: lot.status
      {lot_id, actual_status, lot.winner_id, lot.current_bid}
    end)

    {:reply, {:ok, lots_list}, state}
  end

  @impl true
  def handle_info({:check_deadline, lot_id}, state) do
    case Map.get(state.lots, lot_id) do
      nil ->
        {:noreply, state}

      lot ->
        current_time = System.system_time(:second)

        if current_time >= lot.deadline and lot.status == :open do
          closed_lot = %{lot | status: :closed}
          new_lots = Map.put(state.lots, lot_id, closed_lot)
          {:noreply, %{state | lots: new_lots}}
        else
          {:noreply, state}
        end
    end
  end
end

defmodule Auction do
  def start_server(port) do
    {:ok, server} = AuctionServer.start_link(name: :auction_server)

    {:ok, listen_socket} = :gen_tcp.listen(port, [
      :binary,
      packet: :line,
      active: false,
      reuseaddr: true
    ])

    IO.puts("Auction server listening on port #{port}")
    accept_loop(listen_socket, server)
  end

  defp accept_loop(listen_socket, server) do
    {:ok, client_socket} = :gen_tcp.accept(listen_socket)

    # Transfer socket ownership to the handler before it starts receiving.
    pid = spawn(fn ->
      receive do
        :start -> handle_client(client_socket, server)
      end
    end)
    :ok = :gen_tcp.controlling_process(client_socket, pid)
    send(pid, :start)

    accept_loop(listen_socket, server)
  end

  defp handle_client(socket, server) do
    case :gen_tcp.recv(socket, 0) do
      {:ok, data} ->
        response = process_command(String.trim(data), server)
        :gen_tcp.send(socket, response <> "\n")
        handle_client(socket, server)

      {:error, :closed} ->
        :ok

      {:error, _reason} ->
        :ok
    end
  end

  defp process_command(command, server) do
    parts = String.split(command, " ")

    case parts do
      ["CREATE_LOT", lot_id, min_bid_str, deadline_str] ->
        {min_bid, _} = Integer.parse(min_bid_str)
        {deadline_sec, _} = Integer.parse(deadline_str)

        case AuctionServer.create_lot(server, lot_id, min_bid, deadline_sec) do
          {:ok, lot_id} -> "LOT_CREATED #{lot_id}"
          {:error, reason} -> "ERROR #{reason}"
        end

      ["BID", lot_id, client_id, amount_str, request_id] ->
        {amount, _} = Integer.parse(amount_str)

        case AuctionServer.bid(server, lot_id, client_id, amount, request_id) do
          :ok -> "BID_ACCEPTED"
          {:duplicate, :ok} -> "DUPLICATE"
          {:duplicate, {:error, _}} -> "DUPLICATE"
          {:error, "BID_TOO_LOW"} -> "BID_REJECTED BID_TOO_LOW"
          {:error, "BID_NOT_HIGHER"} -> "BID_REJECTED BID_NOT_HIGHER"
          {:error, "DEADLINE_PASSED"} -> "BID_REJECTED DEADLINE_PASSED"
          {:error, "LOT_CLOSED"} -> "BID_REJECTED LOT_CLOSED"
          {:error, reason} -> "BID_REJECTED #{reason}"
        end

      ["STATUS", lot_id] ->
        case AuctionServer.status(server, lot_id) do
          {:ok, lot_id, status, winner_id, winning_bid} ->
            winner = winner_id || "none"
            "LOT_STATUS #{lot_id} #{status} #{winner} #{winning_bid}"

          {:error, reason} -> "ERROR #{reason}"
        end

      ["LIST"] ->
        case AuctionServer.list(server) do
          {:ok, lots} ->
            if Enum.empty?(lots) do
              "NO_LOTS"
            else
              lots_str = Enum.map_join(lots, "\n", fn {lot_id, status, winner_id, bid} ->
                winner = winner_id || "none"
                "#{lot_id} #{status} #{winner} #{bid}"
              end)
              "LOTS\n#{lots_str}"
            end
        end

      _ ->
        "ERROR INVALID_COMMAND"
    end
  end
end

# Auto-start server when run directly (e.g., elixir auction.ex)
# Set NO_AUTO_START=1 to disable (useful for elixirc compilation)
unless System.get_env("NO_AUTO_START") do
  port = case System.argv() do
    [port_str | _] ->
      case Integer.parse(port_str) do
        {port, _} -> port
        :error -> 5000
      end
    [] ->
      5000
  end

  IO.puts("Starting auction server on port #{port}...")
  Auction.start_server(port)
end
