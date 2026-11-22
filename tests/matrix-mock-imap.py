#!/usr/bin/env python3
import socket
import ssl
import threading

context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
context.load_cert_chain("/test/cert.pem", "/test/key.pem")


def handle(raw):
    with context.wrap_socket(raw, server_side=True) as conn:
        stream = conn.makefile("rb")
        conn.sendall(b"* OK [CAPABILITY IMAP4rev1 IDLE] Test IMAP ready\r\n")
        while line := stream.readline():
            parts = line.decode().strip().split(" ", 2)
            if len(parts) < 2:
                break
            tag, command = parts[:2]
            command = command.upper()
            payload = ""
            if command == "CAPABILITY":
                payload = "* CAPABILITY IMAP4rev1 IDLE\r\n"
            elif command == "LOGIN":
                if "pilot@example.test" not in line.decode() or "test-password" not in line.decode():
                    conn.sendall(f"{tag} NO Invalid test credentials\r\n".encode())
                    continue
            elif command == "LIST":
                payload = '* LIST (\\HasNoChildren) "/" "INBOX"\r\n'
            elif command == "SELECT":
                payload = "* FLAGS (\\Seen)\r\n* 0 EXISTS\r\n* OK [UIDVALIDITY 1]\r\n* OK [UIDNEXT 1]\r\n"
            elif command == "LOGOUT":
                conn.sendall(f"* BYE\r\n{tag} OK Logout\r\n".encode())
                break
            conn.sendall(f"{payload}{tag} OK Completed\r\n".encode())


with socket.socket() as server:
    server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    server.bind(("0.0.0.0", 993))
    server.listen()
    while True:
        conn, _ = server.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()
