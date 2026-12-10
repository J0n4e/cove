import XCTest
import AppKit
import ImageIO
import UniformTypeIdentifiers
#if canImport(Network)
import Network
#endif
@testable import Cove

/// Client hardening round: report-log redaction, image decode caps, response size caps, updater download hosts /
/// size cap / certificate pin, the local AirPlay/Cast server's bind address and the unconfirmed sign-out message.
final class ClientHardeningTests: XCTestCase {

    // MARK: Report log redaction (each leaking line → no secret left)

    /// (log line, secrets that must not survive)
    static let leaks: [(String, [String])] = [
        ("refresh_token=deadbeefcafe0011", ["deadbeefcafe0011"]),
        (#"{"refresh_token":"rtSECRET","access_token":"atSECRET"}"#, ["rtSECRET", "atSECRET"]),
        ("access_token=acc1SECRET&x=1", ["acc1SECRET"]),
        ("Authorization: Bearer brSECRET0123", ["brSECRET0123"]),
        ("sent Bearer br2SECRET to the server", ["br2SECRET"]),
        (#"Authorization: MediaBrowser Device="Mac", DeviceId="devSECRET", Version="1", Token="mbtSECRET""#,
         ["devSECRET", "mbtSECRET"]),
        (#"header MediaBrowser Token="mb2 SPACED""#, ["mb2", "SPACED"]),
        ("X-Emby-Token: xeSECRET", ["xeSECRET"]),
        ("X-API-KEY: xakSECRET", ["xakSECRET"]),
        ("client_secret=csSECRET user_code=ABCD", ["csSECRET"]),
        (#"password="p a s s""#, ["p a s s", " a s"]),
        ("password='q r s t'", ["q r s t"]),
        ("api%5Fkey=pcSECRET1", ["pcSECRET1"]),
        ("ApiKey%3Dpc2SECRET", ["pc2SECRET"]),
        ("%22AccessToken%22%3A%22pc3SECRET%22", ["pc3SECRET"]),
        ("user jon@example.com signed in", ["jon@example.com"]),
        ("/Users/jonas/Library/Logs/Cove.log", ["jonas"]),
        ("ServerId=0123456789abcdef0123456789abcdef", ["0123456789abcdef0123456789abcdef"]),
        (#"{"ServerId":"0123456789abcdef0123456789abcdef","DeviceId":"8d3c1a2b-0000-4000-8000-123456789abc"}"#,
         ["0123456789abcdef0123456789abcdef", "8d3c1a2b-0000-4000-8000-123456789abc"]),
        ("wss://user:pwSECRET@host/socket?api_key=wsSECRET", ["pwSECRET", "wsSECRET"]),
    ]

    func testRedactionTable() {
        for (line, secrets) in Self.leaks {
            let out = ReportIssue.sanitise(line)
            for x in secrets { XCTAssertFalse(out.contains(x), "\(x) survived in: \(out)") }
        }
    }

    func testRedactionKeepsStructureAndNormalText() {
        XCTAssertEqual(ReportIssue.sanitise(#"password="p a s s""#), #"password="<redacted>""#)
        XCTAssertEqual(ReportIssue.sanitise("/Users/jonas/Library/Logs/Cove.log"), "/Users/<user>/Library/Logs/Cove.log")
        XCTAssertEqual(ReportIssue.sanitise("user jon@example.com signed in"), "user <email> signed in")
        // Item ids (Jellyfin ones are GUIDs) and plain numbers stay readable
        let item = "GET /Items/0123456789abcdef0123456789abcdef keep code=-1004"
        XCTAssertEqual(ReportIssue.sanitise(item), item)
        let t = "player: direct play h264 1920x1080, position 12:34.5, version 1.18.12"
        XCTAssertEqual(ReportIssue.sanitise(t), t)
    }

    // MARK: Image decode caps

    private func png(width: Int, height: Int) throws -> Data {
        let ctx = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        ctx.setFillColor(CGColor(red: 0.2, green: 0.4, blue: 0.6, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }

    func testLargeImageDecodesCapped() throws {
        let data = try png(width: 6000, height: 2000)
        let (img, cost) = try XCTUnwrap(ImageCache.decode(data))
        let cg = try XCTUnwrap(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertLessThanOrEqual(max(cg.width, cg.height), ImageCache.maxPixelSize)
        XCTAssertEqual(cg.width, ImageCache.maxPixelSize)
        XCTAssertLessThan(cost, 6000 * 2000 * 4)
    }

    func testSmallImageKeepsItsSize() throws {
        let (img, _) = try XCTUnwrap(ImageCache.decode(try png(width: 800, height: 600)))
        let cg = try XCTUnwrap(img.cgImage(forProposedRect: nil, context: nil, hints: nil))
        XCTAssertEqual(cg.width, 800)
        XCTAssertEqual(cg.height, 600)
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for b in bytes {
            c ^= UInt32(b)
            for _ in 0..<8 { c = (c & 1) != 0 ? (c >> 1) ^ 0xEDB8_8320 : c >> 1 }
        }
        return c ^ 0xFFFF_FFFF
    }

    private static func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let t = Array(type.utf8)
        func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        return be(UInt32(body.count)) + t + body + be(crc32(t + body))
    }

    /// A tiny PNG whose header claims 30000 × 30000 pixels (900 MP): refused, never decoded.
    func testDecompressionBombRefused() {
        func be(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24 & 0xFF), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        let ihdr = be(30000) + be(30000) + [8, 2, 0, 0, 0]
        let idat: [UInt8] = [0x78, 0x9C, 0x03, 0x00, 0x00, 0x00, 0x00, 0x01]
        let bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
            + Self.chunk("IHDR", ihdr) + Self.chunk("IDAT", idat) + Self.chunk("IEND", [])
        XCTAssertNil(ImageCache.decode(Data(bytes)))
    }

    func testSourcePixelLimit() {
        XCTAssertTrue(ImageCache.acceptsSource(width: 3840, height: 2160))
        XCTAssertTrue(ImageCache.acceptsSource(width: 10000, height: 10000))
        XCTAssertFalse(ImageCache.acceptsSource(width: 10001, height: 10000))
        XCTAssertFalse(ImageCache.acceptsSource(width: 50000, height: 50000))
        XCTAssertFalse(ImageCache.acceptsSource(width: 0, height: 100))
        XCTAssertFalse(ImageCache.acceptsSource(width: Int.max, height: 2))
    }

    // MARK: Response size caps

    private func stream(_ count: Int) -> AsyncStream<UInt8> {
        AsyncStream { c in
            for i in 0..<count { c.yield(UInt8(i & 0xFF)) }
            c.finish()
        }
    }

    func testCollectWithinLimit() async throws {
        let d = try await ResponseCap.collect(stream(100), limit: 100)
        XCTAssertEqual(d.count, 100)
        let big = try await ResponseCap.collect(stream(200_000), limit: 200_000)
        XCTAssertEqual(big.count, 200_000)
    }

    func testCollectOverLimitThrows() async {
        for (n, limit) in [(101, 100), (200_001, 200_000), (300_000, 70_000)] {
            do {
                _ = try await ResponseCap.collect(stream(n), limit: limit)
                XCTFail("\(n) bytes passed a \(limit) limit")
            } catch {
                XCTAssertEqual(error as? ResponseCap.TooLarge, ResponseCap.TooLarge(limit: limit))
            }
        }
    }

    func testDeclaredLength() {
        XCTAssertFalse(ResponseCap.declaredTooLarge(-1, limit: 10))
        XCTAssertFalse(ResponseCap.declaredTooLarge(10, limit: 10))
        XCTAssertTrue(ResponseCap.declaredTooLarge(11, limit: 10))
        XCTAssertGreaterThanOrEqual(ResponseCap.json, 64 * 1024 * 1024)
        XCTAssertEqual(ResponseCap.subtitles, 20 * 1024 * 1024)
        XCTAssertEqual(ResponseCap.images, 50 * 1024 * 1024)
    }

    private func stubSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [CapStub.self]
        return URLSession(configuration: cfg)
    }

    func testCappedDataOverNetwork() async throws {
        let s = stubSession()
        // Normal answer passes untouched
        let (d, _) = try await ResponseCap.data(for: URLRequest(url: URL(string: "https://cap.test/ok")!), session: s,
                                                limit: 1000, what: "test")
        XCTAssertEqual(d.count, 500)
        // Body longer than the limit (no Content-Length) is stopped
        do {
            _ = try await ResponseCap.data(for: URLRequest(url: URL(string: "https://cap.test/endless")!), session: s,
                                           limit: 1000, what: "test")
            XCTFail("an over-limit body was accepted")
        } catch { XCTAssertTrue(error is ResponseCap.TooLarge, "\(error)") }
        // A Content-Length over the limit is refused before reading
        do {
            _ = try await ResponseCap.data(for: URLRequest(url: URL(string: "https://cap.test/declared")!), session: s,
                                           limit: 1000, what: "test")
            XCTFail("an over-limit Content-Length was accepted")
        } catch { XCTAssertTrue(error is ResponseCap.TooLarge, "\(error)") }
    }

    // MARK: Updater: hosts, size cap, certificate requirement

    func testUpdaterDownloadHosts() {
        for ok in ["https://github.com/J0n4e/cove/releases/download/v1.20.3/Cove.zip",
                   "https://release-assets.githubusercontent.com/github-production-release-asset/1/x?sp=r",
                   "https://objects.githubusercontent.com/github-production-release-asset-2e65be/1/x",
                   "https://api.github.com/repos/J0n4e/cove/releases/assets/1",
                   "HTTPS://GitHub.com/J0n4e/cove/releases/download/v1/Cove.zip"] {
            XCTAssertTrue(Updater.isAllowedDownloadURL(URL(string: ok)), ok)
        }
        for bad in ["http://github.com/J0n4e/cove/releases/download/v1.20.3/Cove.zip",
                    "https://evil.com/Cove.zip", "https://github.com.evil.com/Cove.zip",
                    "https://evilgithub.com/Cove.zip", "https://raw.githubusercontent.com/x/Cove.zip",
                    "file:///tmp/Cove.zip", "ftp://github.com/Cove.zip"] {
            XCTAssertFalse(Updater.isAllowedDownloadURL(URL(string: bad)), bad)
        }
        XCTAssertFalse(Updater.isAllowedDownloadURL(nil))
    }

    func testUpdaterSizeCap() {
        XCTAssertEqual(Updater.maxZipBytes, 300 * 1024 * 1024)
        XCTAssertFalse(Updater.downloadTooLarge(received: 11_000_000, expected: 11_000_000))
        XCTAssertFalse(Updater.downloadTooLarge(received: 5, expected: -1))
        XCTAssertTrue(Updater.downloadTooLarge(received: 0, expected: Updater.maxZipBytes + 1))
        XCTAssertTrue(Updater.downloadTooLarge(received: Updater.maxZipBytes + 1, expected: -1))
        XCTAssertLessThanOrEqual(Updater.maxSigBytes, 4096)
    }

    func testUpdaterCertificateRequirement() {
        let sha = "0123456789abcdef0123456789abcdef01234567"
        XCTAssertEqual(Updater.requirement(leafSHA1: sha), #"certificate leaf = H"0123456789ABCDEF0123456789ABCDEF01234567""#)
        XCTAssertNil(Updater.requirement(leafSHA1: "abc"))
        XCTAssertNil(Updater.requirement(leafSHA1: "zz23456789abcdef0123456789abcdef01234567"))
        XCTAssertNil(Updater.requirement(leafSHA1: #"0123456789abcdef0123456789abcdef0123456" or anchor apple"#))
        XCTAssertEqual(Updater.codesignArguments(appPath: "/x/Cove.app", leafSHA1: sha),
                       ["-v", "-R", #"=certificate leaf = H"0123456789ABCDEF0123456789ABCDEF01234567""#, "/x/Cove.app"])
        // Ad-hoc / unsigned running app (dev and test builds): plain validity check as before
        XCTAssertEqual(Updater.codesignArguments(appPath: "/x/Cove.app", leafSHA1: nil), ["-v", "/x/Cove.app"])
        XCTAssertEqual(Updater.codesignArguments(appPath: "/x/Cove.app", leafSHA1: "bad"), ["-v", "/x/Cove.app"])
        // The test runner is ad-hoc signed or unsigned in CI: no certificate, so updates keep today's check
        let leaf = Updater.runningLeafCertSHA1()
        if let leaf { XCTAssertNotNil(Updater.requirement(leafSHA1: leaf)) }
    }

    // MARK: Local server bind address

    #if canImport(Network)
    func testLocalServerBindsToOneAddress() {
        let p = CastSubtitleServer.listenParameters(host: "192.168.1.5")
        XCTAssertEqual(p.requiredLocalEndpoint, NWEndpoint.hostPort(host: NWEndpoint.Host("192.168.1.5"), port: .any))
    }
    #endif

    // MARK: Sign-out

    func testSignOutConfirmation() {
        XCTAssertTrue(Emby.revokeConfirmed(status: 204))
        XCTAssertTrue(Emby.revokeConfirmed(status: 200))
        XCTAssertFalse(Emby.revokeConfirmed(status: nil))
        XCTAssertFalse(Emby.revokeConfirmed(status: 401))
        XCTAssertFalse(Emby.revokeConfirmed(status: 500))
        XCTAssertFalse(Emby.revokeConfirmed(status: 302))
        XCTAssertTrue(Emby.signOutUnconfirmedText.hasPrefix("Signed out on this Mac; the server didn't confirm the sign-out"))
    }
}

/// Answers `*.test` requests of the stub session only (never registered globally).
final class CapStub: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "cap.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? ""
        let body: Data
        var headers: [String: String] = [:]
        switch path {
        case "/ok": body = Data(repeating: 1, count: 500); headers["Content-Length"] = "500"
        case "/endless": body = Data(repeating: 2, count: 5000)
        default: body = Data(repeating: 3, count: 10); headers["Content-Length"] = "999999999"
        }
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
