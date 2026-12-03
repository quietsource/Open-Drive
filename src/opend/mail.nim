## Optional invite e-mail (magic link) over SMTP. Only used when [identity] smtp_host is set,
## so a default install makes no outbound connections. Minimal client: implicit TLS (465),
## STARTTLS (587) or plain (25), AUTH PLAIN.
import std/[net, strutils, base64]
import ../odcore/config

proc readReply(s: Socket): (int, string) =
  var full = ""
  while true:
    let line = s.recvLine(timeout = 15000)
    if line.len < 3: raise newException(IOError, "smtp: connection closed")
    full.add line & "\n"
    if line.len == 3 or line[3] == ' ':
      return (parseInt(line[0 ..< 3]), full)

proc cmd(s: Socket, line: string, expect: int): string =
  s.send(line & "\r\n")
  let (c, txt) = readReply(s)
  if c != expect: raise newException(IOError, "smtp: " & txt.strip())
  txt

proc sendInviteMail*(cfg: Config, toEmail, link, code: string, adminEmail = ""): bool =
  ## Sends the invite from the configured admin address: smtp_from when set, else the
  ## inviting administrator's own email, else the SMTP login. Empty smtp_host (the
  ## default) means no outbound connections are ever made: returns false and the caller
  ## shows the link + code to hand over instead.
  if cfg.smtpHost.len == 0: return false
  try:
    let ctx = newContext(verifyMode = CVerifyPeer)
    var s = newSocket()
    defer: s.close()
    s.connect(cfg.smtpHost, Port(cfg.smtpPort), timeout = 15000)
    if cfg.smtpPort == 465: ctx.wrapConnectedSocket(s, handshakeAsClient, cfg.smtpHost)
    let (c, _) = readReply(s)
    if c != 220: return false
    discard s.cmd("EHLO opendrive.local", 250)
    if cfg.smtpPort != 465 and cfg.smtpPort != 25:
      discard s.cmd("STARTTLS", 220)
      ctx.wrapConnectedSocket(s, handshakeAsClient, cfg.smtpHost)
      discard s.cmd("EHLO opendrive.local", 250)
    if cfg.smtpUser.len > 0:
      discard s.cmd("AUTH PLAIN " & base64.encode("\0" & cfg.smtpUser & "\0" & cfg.smtpPass), 235)
    let sender = if cfg.smtpFrom.len > 0: cfg.smtpFrom elif adminEmail.len > 0: adminEmail else: cfg.smtpUser
    for bad in [toEmail, sender]:
      if '\r' in bad or '\n' in bad or '>' in bad: return false
    discard s.cmd("MAIL FROM:<" & sender & ">", 250)
    discard s.cmd("RCPT TO:<" & toEmail & ">", 250)
    discard s.cmd("DATA", 354)
    let body = "You have been invited to " & cfg.instanceName & ".\r\n\r\nOpen this link on your local network to create your password and sign in:\r\n" &
               link & "\r\n\r\nYour email address will already be filled in and cannot be changed; just choose a password (at least 10 characters) and press Create & sign in.\r\n\r\n" &
               "Or enter this one-time code on the invite page: " & code & "\r\n\r\nThe code expires in " &
               $cfg.inviteTtlMin & " minutes and works once.\r\n"
    let msg = "From: " & sender & "\r\nTo: " & toEmail & "\r\nSubject: Your " & cfg.instanceName & " invite\r\n" &
              "Content-Type: text/plain; charset=utf-8\r\n\r\n" & body.replace("\r\n.", "\r\n..")
    s.send(msg & "\r\n.\r\n")
    let (c2, _) = readReply(s)
    discard s.cmd("QUIT", 221)
    c2 == 250
  except CatchableError: false
