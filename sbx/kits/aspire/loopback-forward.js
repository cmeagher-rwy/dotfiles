// Forwards TCP connections from every address on one port to 127.0.0.1 on another, for a service that listens only
// on loopback (Aspire's dashboard), which sbx's port publishing can't reach: it forwards to the sandbox's network
// address. Usage: node loopback-forward.js <listen port> <loopback port>
const net = require('node:net');

const [listenPort, targetPort] = process.argv.slice(2).map(Number);
if (!listenPort || !targetPort) {
  console.error('usage: loopback-forward.js <listen port> <loopback port>');
  process.exit(2);
}

const server = net.createServer((client) => {
  const upstream = net.connect(targetPort, '127.0.0.1');
  client.pipe(upstream).pipe(client);
  // A connection made before the service is up, or dropped by either side, closes both ends.
  const close = () => {
    client.destroy();
    upstream.destroy();
  };
  client.on('error', close);
  upstream.on('error', close);
});
server.on('error', (err) => {
  console.error(`failed: forwarder on ${listenPort}: ${err.message}`);
  process.exit(1);
});
server.listen(listenPort, '0.0.0.0', () => console.log(`forwarding ${listenPort} to 127.0.0.1:${targetPort}`));
