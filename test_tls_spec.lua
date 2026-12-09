-- tls.lua (a copy of Plugin Manager's, any https server allowed): the
-- certificate check and the host-name check it adds where LuaSec does not
-- make one (KOReader v2026.07.2 and older). Up to 1.0.3 the WebDAV password
-- went to https servers unchecked: audit 2026-12-08. Adapted from
-- pluginmanager.koplugin/test_tls_spec.lua; the shared parts are the same.
local DIR = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local TLS = dofile(DIR .. "tls.lua")

-- A certificate with these SAN DNS names and this subject CN.
local function cert(dns, cn)
    return {
        extensions = function() return { ["2.5.29.17"] = dns and { dNSName = dns } or nil } end,
        subject = function() return cn and { { name = "commonName", value = cn } } or {} end,
    }
end

describe("tls.allowedUrl", function()
    it("accepts any https server the reader set, port included", function()
        for _, u in ipairs({
            "https://app.koofr.net/dav/Koofr/",
            "https://cloud.example.org:8443/remote.php/dav/files/me/",
            "HTTPS://NAS.LOCAL/dav",
            "https://[::1]:8443/dav",
        }) do
            assert.is_true(TLS.allowedUrl(u), u)
        end
        assert.are.equal("cloud.example.org", TLS.httpsServerHost("https://Cloud.Example.org:8443/x"))
        assert.are.equal("::1", TLS.httpsServerHost("https://[::1]:8443/dav"))
    end)

    it("refuses plain http, userinfo and anything that is not https", function()
        for _, u in ipairs({
            "http://app.koofr.net/dav/Koofr/",
            "https://app.koofr.net@evil.net/x",
            "https://user:pw@app.koofr.net/x",
            "https://:443/x",
            "https:///x",
            "file:///etc/passwd",
            "",
        }) do
            assert.is_false(TLS.allowedUrl(u), u)
        end
        assert.is_false(TLS.allowedUrl(nil))
    end)
end)

describe("tls.certMatchesHost", function()
    it("matches a SAN name, case-insensitively", function()
        assert.is_true(TLS.certMatchesHost(cert({ "github.com", "www.github.com" }), "GitHub.com"))
    end)

    it("matches a wildcard on exactly one label", function()
        local c = cert({ "*.github.io", "*.githubusercontent.com" })
        assert.is_true(TLS.certMatchesHost(c, "raw.githubusercontent.com"))
        assert.is_false(TLS.certMatchesHost(c, "githubusercontent.com"))
        assert.is_false(TLS.certMatchesHost(c, "a.b.githubusercontent.com"))
    end)

    it("refuses a wildcard on a whole top-level domain", function()
        assert.is_false(TLS.certMatchesHost(cert({ "*.com" }), "github.com"))
    end)

    it("falls back to the common name", function()
        assert.is_true(TLS.certMatchesHost(cert(nil, "api.github.com"), "api.github.com"))
    end)

    it("refuses a certificate for another host", function()
        assert.is_false(TLS.certMatchesHost(cert({ "evil.net" }, "evil.net"), "raw.githubusercontent.com"))
        assert.is_false(TLS.certMatchesHost(nil, "raw.githubusercontent.com"))
    end)
end)

describe("tls.secure", function()
    it("checks certificates when a CA list is found", function()
        local req = {}
        assert.are.equal("peer", TLS.secure(req, "data/ca-bundle.crt"))
        assert.are.equal("peer", req.verify)
        assert.are.equal("data/ca-bundle.crt", req.cafile)
        assert.are.equal("tlsv1_2", req.protocol)
    end)

    it("finds the first readable CA list, KOReader's own first", function()
        local seen = {}
        local open = function(p)
            seen[#seen + 1] = p
            if p == "/etc/ssl/certs/ca-certificates.crt" then return { close = function() end } end
        end
        assert.are.equal("/etc/ssl/certs/ca-certificates.crt", TLS.caFile(open))
        assert.are.equal("data/ca-bundle.crt", seen[1])
        assert.is_nil(TLS.caFile(function() end))
    end)
end)

describe("tls.withHostCheck", function()
    -- A stand-in for LuaSec's SSL:Connection methods.
    local function methods(peer_cert)
        local m = {}
        m.sni = function(sock, host) sock.sni_host = host; return true end
        m.dohandshake = function() return true end
        m.getpeercertificate = function() return peer_cert end
        return m
    end

    local function connect(m, host)
        local sock = setmetatable({}, { __index = m })
        sock:sni(host)
        return sock:dohandshake()
    end

    it("lets a connection through when the certificate names its host", function()
        local m = methods(cert({ "raw.githubusercontent.com" }))
        local ok = TLS.withHostCheck(m, function() return connect(m, "raw.githubusercontent.com") end)
        assert.is_true(ok)
    end)

    it("fails the handshake when the certificate names another host", function()
        local m = methods(cert({ "evil.net" }))
        local ok, err = TLS.withHostCheck(m, function() return connect(m, "raw.githubusercontent.com") end)
        assert.is_nil(ok)
        assert.are.equal("hostname does not match certificate", err)
    end)

    it("checks each connection against its own host (redirects)", function()
        local m = methods(cert({ "api.github.com" }))
        local first, second
        TLS.withHostCheck(m, function()
            first = connect(m, "api.github.com")
            second = connect(m, "codeload.github.com")
        end)
        assert.is_true(first)
        assert.is_nil(second)
    end)

    it("puts LuaSec's methods back, even when the request raises", function()
        local m = methods(cert({ "x" }))
        local sni, hs = m.sni, m.dohandshake
        assert.has_error(function() TLS.withHostCheck(m, function() error("boom") end) end)
        assert.are.equal(sni, m.sni)
        assert.are.equal(hs, m.dohandshake)
        TLS.withHostCheck(m, function() return true end)
        assert.are.equal(sni, m.sni)
    end)
end)

describe("tls.request", function()
    it("never sends a request to an address outside the list", function()
        local sent = 0
        local https = { request = function() sent = sent + 1; return 1, 200 end }
        local r, err = TLS.request(https, { url = "http://evil.net/manifest.json" }, { checkhostname = function() end })
        assert.is_nil(r)
        assert.truthy(err:find("blocked address", 1, true))
        assert.are.equal(0, sent)
    end)

    it("passes the request on with certificate checks where LuaSec checks host names", function()
        local got
        local https = { request = function(req) got = req; return 1, 200 end }
        local r, code = TLS.request(https, { url = "https://app.koofr.net/dav/Koofr/" }, { checkhostname = function() end })
        assert.are.equal(1, r)
        assert.are.equal(200, code)
        if TLS.caFile() then assert.are.equal("peer", got.verify) end
    end)
end)

describe("tls.describe", function()
    it("turns transport errors into messages a reader can act on", function()
        assert.truthy(TLS.describe("certificate verify failed"):find("date and time", 1, true))
        assert.truthy(TLS.describe("hostname does not match certificate"):find("not the one expected", 1, true))
        assert.truthy(TLS.describe("blocked address: http://x"):find("not one this plugin", 1, true))
        assert.is_nil(TLS.describe("timeout"))
        assert.is_nil(TLS.describe(404))
    end)
end)

-- "Trust this server" (2026-12-09): a server of one's own with a self-signed
-- certificate, or reached by its IP address, is refused by default; the
-- owner can pin that exact certificate for that host only.
describe("tls pinned certificate", function()
    local FP = "AA:BB:CC"
    local function pcert(fp)
        return { digest = function() return (fp:gsub(":", ""):lower()) end }
    end
    local function methods(peer)
        local m = {}
        m.sni = function(sock, host) sock.h = host; return true end
        m.dohandshake = function() return true end
        m.getpeercertificate = function() return peer end
        m.checkhostname = function() return false end   -- LuaSec's own check
        return m
    end
    local function connect(m, host)
        local sock = setmetatable({}, { __index = m })
        sock:sni(host)
        local ok, err = sock:dohandshake()
        if not ok then return nil, err end
        if not sock:checkhostname(host) then return nil, "hostname does not match certificate" end
        return true
    end

    it("formats a fingerprint as colon-separated upper-case pairs", function()
        assert.are.equal("AA:BB:CC", TLS.fingerprint(pcert("aabbcc")))
        assert.is_nil(TLS.fingerprint(nil))
    end)

    it("accepts the pinned certificate on its host, LuaSec's host check included", function()
        local m = methods(pcert(FP))
        local ok = TLS.withPin(m, { host = "192.168.1.10", sha256 = FP }, function()
            return connect(m, "192.168.1.10")
        end)
        assert.is_true(ok)
    end)

    it("refuses another certificate, and the pinned one on another host", function()
        local m = methods(pcert("11:22:33"))
        local ok, err = TLS.withPin(m, { host = "nas.local", sha256 = FP }, function()
            return connect(m, "nas.local")
        end)
        assert.is_nil(ok)
        assert.are.equal("pinned certificate does not match", err)
        local m2 = methods(pcert(FP))
        local ok2 = TLS.withPin(m2, { host = "nas.local", sha256 = FP }, function()
            return connect(m2, "evil.example")
        end)
        assert.is_nil(ok2)
    end)

    it("puts LuaSec's methods back", function()
        local m = methods(pcert(FP))
        local sni, hs, chk = m.sni, m.dohandshake, m.checkhostname
        TLS.withPin(m, { host = "x", sha256 = FP }, function() end)
        assert.are.equal(sni, m.sni); assert.are.equal(hs, m.dohandshake); assert.are.equal(chk, m.checkhostname)
    end)

    it("uses the pin only for its host, the normal checks otherwise", function()
        local real = TLS.connectionMethods
        local m = methods(pcert(FP))
        TLS.connectionMethods = function() return m end
        local seen
        local https = { request = function(req) seen = req; return 1, 200 end }
        TLS.request(https, { url = "https://nas.local/dav" }, { checkhostname = function() end },
            { host = "nas.local", sha256 = FP })
        assert.are.equal("none", seen.verify)        -- the pin replaces the CA check
        TLS.request(https, { url = "https://other.example/dav" }, { checkhostname = function() end },
            { host = "nas.local", sha256 = FP })
        assert.are_not.equal("none", TLS.caFile() and seen.verify or "x")
        TLS.connectionMethods = real
    end)

    it("ignores a malformed pin", function()
        assert.is_false(TLS.validPin({ host = "x" }))
        assert.is_false(TLS.validPin({ host = "", sha256 = FP }))
        assert.is_true(TLS.validPin({ host = "x", sha256 = FP }))
    end)

    it("says that a pinned certificate changed", function()
        assert.truthy(TLS.describe("pinned certificate does not match"):find("changed", 1, true))
    end)
end)
