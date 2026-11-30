// od-agent — menu-bar status for the host. Reads `odctl status --json` / `odctl pair --json`; it holds
// no secrets of its own. UNTESTED: written without access to macOS, build it with `swift build -c release`.
import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins
import IOKit.pwr_mgt

struct Device: Decodable, Identifiable { let id: Int; let name: String; let email: String; let revoked: Bool }
struct UserRow: Decodable { let email: String; let role: String; let state: String }
struct Status: Decodable {
  let instance: String; let ca_fingerprint: String; let addresses: [String]; let files: Int
  let devices: [Device]; let users: [UserRow]
}
struct Pairing: Decodable { let code: String; let uri: String; let expires_in: Int }

func odctl(_ args: [String]) -> Data? {
  let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/local/bin/odctl")
  p.arguments = ["--config", "/etc/opendrive/opend.toml"] + args
  let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
  do { try p.run() } catch { return nil }
  let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
  return p.terminationStatus == 0 ? d : nil
}

@MainActor final class Model: ObservableObject {
  @Published var status: Status?
  @Published var pairing: Pairing?
  private var assertion: IOPMAssertionID = 0
  init() {
    // keep the always-on host awake while the agent runs (opend also asserts via caffeinate)
    IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleSystemSleep as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                "Open Drive is serving files" as CFString, &assertion)
    refresh(); Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in Task { @MainActor in self.refresh() } }
  }
  func refresh() { if let d = odctl(["status", "--json"]) { status = try? JSONDecoder().decode(Status.self, from: d) } }
  func newPairing() {
    guard let owner = status?.users.first(where: { $0.state == "active" }) else { return }
    if let d = odctl(["pair", owner.email, "--json"]) { pairing = try? JSONDecoder().decode(Pairing.self, from: d); showQR() }
  }
  func showQR() {
    guard let p = pairing else { return }
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 360, height: 460), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.title = "Pair a device"; w.center(); w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: PairView(p: p, fp: status?.ca_fingerprint ?? ""))
    w.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
  }
}

struct PairView: View {
  let p: Pairing; let fp: String
  var body: some View {
    VStack(spacing: 12) {
      Image(nsImage: qr(p.uri)).interpolation(.none).resizable().frame(width: 260, height: 260)
      Text(p.code).font(.system(.title2, design: .monospaced)).textSelection(.enabled)
      Text("Expires in 10 minutes · works once").font(.caption).foregroundStyle(.secondary)
      Text("CA fingerprint\n\(fp)").font(.system(size: 9, design: .monospaced)).multilineTextAlignment(.center).textSelection(.enabled)
    }.padding()
  }
  func qr(_ s: String) -> NSImage {
    let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "M"
    let img = f.outputImage!.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
    let rep = NSCIImageRep(ciImage: img); let n = NSImage(size: rep.size); n.addRepresentation(rep); return n
  }
}

@main struct OdAgent: App {
  @StateObject private var m = Model()
  var body: some Scene {
    MenuBarExtra { // lock glyph: transport is always TLS 1.3, there is nothing for the user to fix
      if let s = m.status {
        Text(s.instance).font(.headline)
        Text("\(s.files) files · \(s.addresses.first ?? "no network")")
        Divider()
        Text("Paired devices").font(.caption)
        ForEach(s.devices.filter { !$0.revoked }) { d in Text("\(d.name) — \(d.email)") }
        if s.devices.allSatisfy({ $0.revoked }) { Text("none yet").foregroundStyle(.secondary) }
        Divider()
        Button("Show pairing QR…") { m.newPairing() }
        Button("Copy CA fingerprint") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(s.ca_fingerprint, forType: .string) }
        Button("Open admin panel") { NSWorkspace.shared.open(URL(string: "https://localhost:7779/")!) }
      } else { Text("opend is not running") }
      Divider(); Button("Quit") { NSApp.terminate(nil) }
    } label: { Image(systemName: "lock.fill") }
  }
}
