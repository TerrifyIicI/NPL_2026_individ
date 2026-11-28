#!/usr/bin/env ruby
# frozen_string_literal: true

require 'socket'
require 'optparse'

# KV Storage with pub/sub support
class KVStore
  def initialize
    @storage = {}
    @subscriptions = Hash.new { |h, k| h[k] = [] }
    @mutex = Mutex.new
  end

  def set(key, value)
    @mutex.synchronize do
      @storage[key] = value
      notify(key, value)
    end
  end

  def get(key)
    @mutex.synchronize { @storage[key] }
  end

  def delete(key)
    @mutex.synchronize do
      value = @storage.delete(key)
      notify(key, nil) if value
      value
    end
  end

  def subscribe(key, client)
    @mutex.synchronize do
      @subscriptions[key] << client unless @subscriptions[key].include?(client)
    end
  end

  def unsubscribe(key, client)
    @mutex.synchronize do
      @subscriptions[key].delete(client)
    end
  end

  def unsubscribe_all(client)
    @mutex.synchronize do
      @subscriptions.each_value { |clients| clients.delete(client) }
    end
  end

  private

  def notify(key, value)
    @subscriptions[key].each do |client|
      begin
        client.puts("NOTIFY #{key} #{value}")
      rescue IOError, Errno::EPIPE, Errno::ECONNRESET
        # Client disconnected, will be cleaned up elsewhere
      end
    end
  end
end

# Server implementation
class Server
  def initialize(port, mode)
    @port = port
    @mode = mode
    @store = KVStore.new
    @server = TCPServer.new(port)
    @clients = []
    @buffers = {}
    @running = true
    puts "Server started on port #{port} in #{mode} mode"
  end

  def run
    case @mode
    when 'threads'
      run_threads
    when 'select'
      run_select
    else
      raise "Unknown mode: #{@mode}"
    end
  end

  private

  def run_threads
    loop do
      client = @server.accept
      @clients << client
      Thread.new(client) { |c| handle_client(c) }
    end
  rescue Interrupt
    shutdown
  end

  def run_select
    loop do
      ready = IO.select([@server] + @clients, nil, nil, 1)
      next unless ready

      ready[0].each do |socket|
        if socket == @server
          client = @server.accept
          @clients << client
        else
          handle_client_select(socket)
        end
      end
    end
  rescue Interrupt
    shutdown
  end

  def handle_client(client)
    loop do
      line = client.gets
      break unless line

      line = line.strip
      break if process_command(client, line) == :quit
    end
  rescue IOError, Errno::ECONNRESET, Errno::EPIPE
    # Client disconnected
  ensure
    cleanup_client(client)
  end

  def handle_client_select(client)
    data = client.read_nonblock(4096, exception: false)
    case data
    when :wait_readable
      return
    when nil
      cleanup_client(client)
      return
    end
    buffer = @buffers.fetch(client, '') + data
    while (newline = buffer.index("\n"))
      line = buffer.slice!(0, newline + 1).strip
      if process_command(client, line) == :quit
        cleanup_client(client)
        return
      end
    end
    @buffers[client] = buffer
  rescue IOError, Errno::ECONNRESET, Errno::EPIPE
    cleanup_client(client)
  end

  def process_command(client, line)
    parts = line.split(' ', 3)
    command = parts[0]

    case command
    when 'SET'
      key, value = parts[1], parts[2]
      if key && value
        @store.set(key, value)
        client.puts('OK')
      else
        client.puts('ERROR')
      end
    when 'GET'
      key = parts[1]
      if key
        value = @store.get(key)
        if value
          client.puts("VALUE #{value}")
        else
          client.puts('NOTFOUND')
        end
      else
        client.puts('ERROR')
      end
    when 'DEL'
      key = parts[1]
      if key
        value = @store.delete(key)
        client.puts(value ? 'OK' : 'NOTFOUND')
      else
        client.puts('ERROR')
      end
    when 'SUB'
      key = parts[1]
      if key
        @store.subscribe(key, client)
        client.puts('OK')
      else
        client.puts('ERROR')
      end
    when 'UNSUB'
      key = parts[1]
      if key
        @store.unsubscribe(key, client)
        client.puts('OK')
      else
        client.puts('ERROR')
      end
    when 'QUIT'
      client.puts('OK')
      return :quit
    else
      client.puts('ERROR')
    end
    nil
  end

  def cleanup_client(client)
    @store.unsubscribe_all(client)
    @clients.delete(client)
    @buffers.delete(client)
    client.close unless client.closed?
  rescue IOError
    # Already closed
  end

  def shutdown
    puts "\nShutting down..."
    @clients.each { |c| c.close rescue nil }
    @server.close
    exit
  end
end

# Parse CLI arguments
options = { port: 5000, mode: 'threads' }
OptionParser.new do |opts|
  opts.on('--port PORT', Integer, 'Port to listen on') { |v| options[:port] = v }
  opts.on('--mode MODE', %w[threads select], 'Connection handling: threads (default), select (optional)') { |v| options[:mode] = v }
end.parse!

server = Server.new(options[:port], options[:mode])
server.run
