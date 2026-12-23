// Passes sealed messages between the Mac sharing a script and the Macs that joined it.
// It can't read them (the app encrypts with the invite) and it stores nothing.
import { DurableObject } from "cloudflare:workers";

const PATH = /^\/v1\/([0-9a-f]{32})\/(host|guest)$/;
const LARGEST = 512 * 1024;
const MOST_GUESTS = 8;

// Host messages start with 4 bytes naming a guest and 1 byte saying what this is.
const DATA = 0, OPEN = 1, CLOSE = 2;

export default {
	async fetch(request, env) {
		const match = PATH.exec(new URL(request.url).pathname);
		if (!match) return new Response("Not found", { status: 404 });
		if (request.headers.get("Upgrade") !== "websocket") return new Response("Expected a WebSocket", { status: 426 });
		const { success } = await env.CONNECTS.limit({ key: request.headers.get("CF-Connecting-IP") ?? "local" });
		if (!success) return new Response("Too many connections", { status: 429 });
		return env.ROOMS.get(env.ROOMS.idFromName(match[1])).fetch(request);
	},
};

export class Room extends DurableObject {
	constructor(ctx, env) {
		super(ctx, env);
		// Answered without waking the room, so an idle script costs nothing.
		ctx.setWebSocketAutoResponse(new WebSocketRequestResponsePair("ping", "pong"));
	}

	/** Sockets still in use. One that is closing can linger in getWebSockets. */
	live(tag) {
		return this.ctx.getWebSockets(tag).filter((ws) => ws.readyState === WebSocket.OPEN && !ws.deserializeAttachment()?.gone);
	}

	host() {
		return this.live("host")[0];
	}

	async fetch(request) {
		const isHost = request.url.endsWith("/host");
		if (isHost) {
			// The same person coming back after a dropout. Guests reconnect to the new socket.
			for (const ws of [...this.live("host"), ...this.live("guest")]) this.end(ws, 4001, "Host reconnected");
		} else {
			if (!this.host()) return new Response("Nobody is sharing this", { status: 404 });
			if (this.live("guest").length >= MOST_GUESTS) return new Response("Full", { status: 409 });
		}
		const [client, server] = Object.values(new WebSocketPair());
		const id = crypto.getRandomValues(new Uint32Array(1))[0];
		this.ctx.acceptWebSocket(server, isHost ? ["host"] : ["guest", `g${id}`]);
		server.serializeAttachment({ isHost, id });
		if (!isHost) this.toHost(id, OPEN);
		return new Response(null, { status: 101, webSocket: client });
	}

	toHost(id, type, data = new ArrayBuffer(0)) {
		const frame = new Uint8Array(5 + data.byteLength);
		const view = new DataView(frame.buffer);
		view.setUint32(0, id);
		view.setUint8(4, type);
		frame.set(new Uint8Array(data), 5);
		this.host()?.send(frame);
	}

	end(ws, code, reason) {
		ws.serializeAttachment({ ...ws.deserializeAttachment(), gone: true });
		try {
			ws.close(code, reason);
		} catch {}
	}

	webSocketMessage(ws, message) {
		const me = ws.deserializeAttachment();
		if (me.gone) return;
		if (typeof message === "string" || message.byteLength > LARGEST) return this.leave(ws, 1009, "Unexpected message");
		if (!me.isHost) return this.toHost(me.id, DATA, message);
		if (message.byteLength < 5) return;
		const view = new DataView(message);
		const guest = this.live(`g${view.getUint32(0)}`)[0];
		if (!guest) return;
		if (view.getUint8(4) === CLOSE) this.end(guest, 1000, "Closed by host");
		else if (view.getUint8(4) === DATA) guest.send(message.slice(5));
	}

	/** Tells whoever is on the other side, once, that this socket has gone. */
	leave(ws, code = 1000, reason = "") {
		const me = ws.deserializeAttachment();
		const already = me.gone;
		this.end(ws, code, reason);
		if (already) return;
		if (me.isHost) for (const guest of this.live("guest")) this.end(guest, 4000, "Host left");
		else this.toHost(me.id, CLOSE);
	}

	webSocketClose(ws) {
		this.leave(ws);
	}

	webSocketError(ws) {
		this.leave(ws, 1011);
	}
}
