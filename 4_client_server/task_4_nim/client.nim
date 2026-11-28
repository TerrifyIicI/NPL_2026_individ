# Console client for the asynchronous document search server.
# Usage: nim c -r client.nim 127.0.0.1 7000
import net, strutils, os

proc main() =
  let host = if paramCount() >= 1: paramStr(1) else: "127.0.0.1"
  let portNumber = if paramCount() >= 2: parseInt(paramStr(2)) else: 7000
  if portNumber < 1 or portNumber > 65535:
    quit("Port must be between 1 and 65535", 1)

  var socket = newSocket()
  socket.connect(host, Port(portNumber))
  echo "Connected. Commands: SEARCH words..., INDEX id text..., STATS; Ctrl+D to exit."
  try:
    while true:
      stdout.write("> ")
      stdout.flushFile()
      let command = stdin.readLine().strip()
      if command.len == 0: continue
      if command.toUpperAscii() == "QUIT": break
      socket.send(command & "\r\n")
      let header = socket.recvLine()
      if header.len == 0: break
      echo header
      if header.startsWith("RESULTS "):
        let count = parseInt(header[8..^1])
        for i in 0..<count:
          echo socket.recvLine()
  except EOFError:
    discard
  finally:
    socket.close()

when isMainModule:
  main()
