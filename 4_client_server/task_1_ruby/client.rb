#!/usr/bin/env ruby
# frozen_string_literal: true
# Console client for the line-based KV protocol.
require 'socket'
require 'optparse'

options = { host: '127.0.0.1', port: 5000 }
OptionParser.new do |opts|
  opts.on('--host HOST', String) { |value| options[:host] = value }
  opts.on('--port PORT', Integer) { |value| options[:port] = value }
end.parse!

socket = TCPSocket.new(options[:host], options[:port])
puts "Connected to #{options[:host]}:#{options[:port]}"
puts 'Commands: SET key value, GET key, DEL key, SUB key, UNSUB key, QUIT'
reader = Thread.new do
  while (line = socket.gets)
    puts line.chomp
  end
rescue IOError, Errno::ECONNRESET
  warn 'Connection closed by server'
end
begin
  $stdin.each_line do |line|
    command = line.strip
    next if command.empty?
    socket.puts(command)
    break if command.upcase == 'QUIT'
  end
ensure
  socket.close_write rescue nil
  reader.join(1)
  socket.close rescue nil
end
