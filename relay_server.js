
const net = require("net");
const dgram = require("dgram");
const crypto = require("crypto");

const TCP_PORT = 19134;
const UDP_PORT = 19133;
const RELAY_LAN_IP = "192.168.1.11";

const MAGIC = Buffer.from("OMLT");
const VERSION = 1;

const TYPE_REGISTER = 1;
const TYPE_DATA = 2;
const TYPE_ACK = 3;

const HEADER_SIZE = 60;
const MAX_PACKET_SIZE = 65507;

const rooms = new Map();
const clients = new Map();

function createRoomCode() {
  let code;

  do {
    code = String(100000 + crypto.randomInt(900000));
  } while (rooms.has(code));

  return code;
}

function sendControl(socket, data) {
  if (socket && !socket.destroyed) {
    socket.write(JSON.stringify(data) + "\n");
  }
}

function buildPacket(type, room, token, payload = Buffer.alloc(0)) {
  const packet = Buffer.alloc(HEADER_SIZE + payload.length);

  MAGIC.copy(packet, 0);
  packet.writeUInt8(VERSION, 4);
  packet.writeUInt8(type, 5);
  packet.write(room, 6, 6, "ascii");
  packet.write(token, 12, 48, "ascii");

  payload.copy(packet, HEADER_SIZE);

  return packet;
}

function parsePacket(packet) {
  if (!Buffer.isBuffer(packet)) return null;

  if (
    packet.length < HEADER_SIZE ||
    packet.length > MAX_PACKET_SIZE
  ) {
    return null;
  }

  if (!packet.subarray(0, 4).equals(MAGIC)) return null;
  if (packet.readUInt8(4) !== VERSION) return null;

  const type = packet.readUInt8(5);
  const room = packet.toString("ascii", 6, 12);
  const token = packet.toString("ascii", 12, 60);

  if (!/^\d{6}$/.test(room)) return null;
  if (!/^[a-f0-9]{48}$/.test(token)) return null;

  return {
    type,
    room,
    token,
    payload: packet.subarray(HEADER_SIZE)
  };
}

function createClient(socket, room, role) {
  const token = crypto.randomBytes(24).toString("hex");

  const client = {
    socket,
    room,
    token,
    role,
    udpAddress: null,
    proxy: null,
    guestAddress: null,
    closed: false
  };

  clients.set(token, client);

  return client;
}

function sendUdp(target, packet) {
  if (
    !target ||
    target.closed ||
    !target.udpAddress
  ) {
    return;
  }

  udpServer.send(
    packet,
    target.udpAddress.port,
    target.udpAddress.address,
    error => {
      if (error) {
        console.error("[UDP SEND]", error.message);
      }
    }
  );
}

function closeProxy(client) {
  if (!client || !client.proxy) return;

  try {
    client.proxy.close();
  } catch (_) {}

  client.proxy = null;
  client.guestAddress = null;
}

function removeClient(client) {
  if (!client) return;

  clients.delete(client.token);
  closeProxy(client);

  const room = rooms.get(client.room);

  if (!room) return;

  if (room.host === client) {
    for (const guest of room.guests) {
      guest.closed = true;
      closeProxy(guest);

      sendControl(guest.socket, {
        type: "host_disconnected"
      });
    }

    rooms.delete(client.room);

    console.log("[ROOM CLOSED]", client.room);

    return;
  }

  room.guests = room.guests.filter(
    item => item !== client
  );

  if (room.host && !room.host.closed) {
    sendControl(room.host.socket, {
      type: "guest_left"
    });
  }
}

// ======================================================
// GUEST RAW UDP PROXY
// ======================================================

function createGuestProxy(host, guest, callback) {
  const proxy = dgram.createSocket("udp4");

  proxy.on("error", error => {
    console.error("[GUEST PROXY]", error.message);

    if (guest.proxy === proxy) {
      closeProxy(guest);
    }

    callback(error);
  });

  proxy.on("message", (payload, remote) => {
    if (guest.closed || host.closed) return;
    if (!host.udpAddress) return;

    guest.guestAddress = {
      address: remote.address,
      port: remote.port
    };

    console.log(
      `[GUEST UDP RECEIVED] ${remote.address}:${remote.port} | ${payload.length} bytes`
    );

    // IMPORTANT:
    // Guest packets must use the GUEST token.
    // Relay will identify this packet as Guest DATA
    // and forward it to the Host using the Host token.

    const outgoing = buildPacket(
      TYPE_DATA,
      guest.room,
      host.token,
      payload
    );

    sendUdp(host, outgoing);

    console.log(
      `[GUEST -> HOST] Room ${guest.room} | ${payload.length} bytes`
    );
  });

  proxy.bind(0, "0.0.0.0", () => {
    guest.proxy = proxy;

    const port = proxy.address().port;

    console.log("--------------------------------");
    console.log("[TUNNEL] Guest proxy ready");
    console.log("Room:", guest.room);
    console.log(
      "Host UDP:",
      host.udpAddress.address + ":" + host.udpAddress.port
    );
    console.log("Guest UDP port:", port);
    console.log("--------------------------------");

    callback(null, port);
  });
}

// ======================================================
// HOST -> GUEST
// ======================================================

function sendHostPacketToGuests(room, payload) {
  if (!room) return;

  for (const guest of room.guests) {
    if (
      guest.closed ||
      !guest.proxy ||
      !guest.guestAddress
    ) {
      continue;
    }

    guest.proxy.send(
      payload,
      guest.guestAddress.port,
      guest.guestAddress.address,
      error => {
        if (error) {
          console.error("[HOST -> GUEST ERROR]", error.message);
        } else {
          console.log(
            `[HOST -> GUEST] ${guest.guestAddress.address}:${guest.guestAddress.port} | ${payload.length} bytes`
          );
        }
      }
    );
  }
}

// ======================================================
// TCP ROOM SERVER
// ======================================================

const tcpServer = net.createServer(socket => {
  socket.setEncoding("utf8");

  let buffer = "";
  let client = null;

  console.log("[TCP] Client connected");

  socket.on("data", chunk => {
    buffer += chunk;

    if (buffer.length > 16384) {
      socket.destroy();
      return;
    }

    let index;

    while ((index = buffer.indexOf("\n")) !== -1) {
      const line = buffer.slice(0, index).trim();

      buffer = buffer.slice(index + 1);

      if (!line) continue;

      let message;

      try {
        message = JSON.parse(line);
      } catch (_) {
        sendControl(socket, {
          type: "error",
          message: "Invalid JSON"
        });

        continue;
      }

      // CREATE ROOM
      if (message.type === "create") {
        if (client) continue;

        const code = createRoomCode();

        client = createClient(socket, code, "host");

        rooms.set(code, {
          host: client,
          guests: []
        });

        console.log("[ROOM CREATED]", code);

        sendControl(socket, {
          type: "created",
          room: code,
          token: client.token
        });

        continue;
      }

      // JOIN ROOM
      if (message.type === "join") {
        if (client) continue;

        const code = String(message.room || "");

        if (!/^\d{6}$/.test(code)) {
          sendControl(socket, {
            type: "error",
            message: "Invalid room code"
          });

          continue;
        }

        const room = rooms.get(code);

        if (!room || room.host.closed) {
          sendControl(socket, {
            type: "error",
            message: "Room not found"
          });

          continue;
        }

        const host = room.host;

        if (!host.udpAddress) {
          sendControl(socket, {
            type: "error",
            message: "Host tunnel is not registered yet"
          });

          continue;
        }

        client = createClient(socket, code, "guest");

        room.guests.push(client);

        console.log("[GUEST JOINING]", code);

        createGuestProxy(host, client, (error, proxyPort) => {
          if (error) {
            sendControl(socket, {
              type: "error",
              message: "Cannot create guest UDP proxy"
            });

            removeClient(client);
            client = null;

            return;
          }

          sendControl(socket, {
            type: "joined",
            room: code,
            token: client.token,
            serverAddress: RELAY_LAN_IP,
            proxyPort
          });

          sendControl(host.socket, {
            type: "guest_joined"
          });

          console.log(
            "[GUEST READY]",
            RELAY_LAN_IP + ":" + proxyPort
          );
        });

        continue;
      }

      if (message.type === "ping") {
        sendControl(socket, {
          type: "pong"
        });
      }
    }
  });

  socket.on("close", () => {
    if (client) {
      client.closed = true;
      removeClient(client);
    }

    console.log("[TCP] Client disconnected");
  });

  socket.on("error", error => {
    console.error("[TCP ERROR]", error.message);
  });
});

// ======================================================
// OMLT UDP SERVER
// ======================================================

const udpServer = dgram.createSocket("udp4");

udpServer.on("message", (packet, remote) => {
  const message = parsePacket(packet);

  if (!message) return;

  const client = clients.get(message.token);

  if (!client || client.closed) return;
  if (client.room !== message.room) return;

  const room = rooms.get(client.room);

  if (!room) return;

  // REGISTER
  if (message.type === TYPE_REGISTER) {
    if (message.payload.length !== 0) return;

    client.udpAddress = {
      address: remote.address,
      port: remote.port
    };

    const ack = buildPacket(
      TYPE_ACK,
      client.room,
      client.token
    );

    sendUdp(client, ack);

    console.log(
      "[UDP REGISTERED]",
      client.role,
      client.room,
      remote.address + ":" + remote.port
    );

    return;
  }

  if (message.type !== TYPE_DATA) return;
  if (message.payload.length === 0) return;

  // --------------------------------------------------
  // GUEST -> HOST
  // --------------------------------------------------

  if (client.role === "guest") {
    const host = room.host;

    if (!host || host.closed || !host.udpAddress) {
      console.log("[GUEST DATA] Host is not available");
      return;
    }

    // Rebuild packet using HOST token.
    // Host Tunnel will now recognize this as its DATA.

    const outgoing = buildPacket(
      TYPE_DATA,
      host.room,
      host.token,
      message.payload
    );

    sendUdp(host, outgoing);

    console.log(
      `[GUEST DATA -> HOST] Room ${client.room} | ${message.payload.length} bytes`
    );

    return;
  }

  // --------------------------------------------------
  // HOST -> GUEST
  // --------------------------------------------------

  if (client.role === "host") {
    console.log(
      `[HOST DATA -> GUESTS] Room ${client.room} | ${message.payload.length} bytes`
    );

    sendHostPacketToGuests(
      room,
      message.payload
    );

    return;
  }
});

// ======================================================
// SERVER STARTUP
// ======================================================

udpServer.on("error", error => {
  console.error("[UDP SERVER ERROR]", error);
});

tcpServer.listen(TCP_PORT, "0.0.0.0", () => {
  console.log("[TCP] Listening on", TCP_PORT);
});

udpServer.bind(UDP_PORT, "0.0.0.0", () => {
  console.log("[UDP] Listening on", UDP_PORT);
});

console.log("Omlet Reborn OMLT Tunnel Relay starting...");
