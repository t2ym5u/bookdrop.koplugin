-- busted specs for bookdrop_sync.lua's transport: which library a request
-- goes through, certificate checks for https servers, and redirects.
--
-- Up to 1.0.3 (audit 2026-12-08): https servers were reached without any
-- certificate check on older KOReader (LuaSec's default verify = "none"),
-- and no redirect was ever followed (but LuaSocket would have sent the
-- Basic auth header on to whatever host the server named, had it been
-- asked to). A fake network stands in for
-- LuaSocket / LuaSec; tls.lua is the real one.
local dir = debug.getinfo(1, "S").source:sub(2):match("(.*[/\\])") or "./"
local L = dofile(dir .. "bookdrop_logic.lua")
local TLS = dofile(dir .. "tls.lua")
local Sync = dofile(dir .. "bookdrop_sync.lua")
local lfs = require("lfs")

local ltn12 = {
    sink = { table = function(t)
        return function(chunk) if chunk then t[#t + 1] = chunk end; return 1 end
    end },
    source = { string = function(s)
        local done = false
        return function() if done then return nil end; done = true; return s end
    end },
}
local mime = { b64 = function(s) return "B64(" .. s .. ")" end }

-- A network: routes[url] = { code, headers, body } (or a function(req)).
-- Each request is logged with the library it went through.
local function network(routes)
    local net = { log = {} }
    local function serve(via)
        return function(req)
            local route = routes[req.url]
            net.log[#net.log + 1] = { via = via, req = req, url = req.url,
                                      auth = req.headers and req.headers.Authorization }
            if type(route) == "function" then return route(req) end
            if not route then return nil, "host not found" end
            if route.body and req.sink then
                req.sink(route.body)
                req.sink(nil)
            end
            return 1, route.code, route.headers or {}
        end
    end
    net.http = { request = serve("http") }
    net.https = { request = serve("https") }
    return net
end

local function engine(net)
    return Sync.new{ http = net.http, https = net.https, tls = TLS, ltn12 = ltn12,
                     mime = mime, lfs = lfs, logic = L }
end

local cfg = { server = "https://dav.example.org/dav/", username = "me", password = "pw" }

-- LuaSec checks host names itself here: tls.lua adds no hook of its own.
local saved_ssl
setup(function()
    saved_ssl = package.loaded.ssl
    package.loaded.ssl = { checkhostname = function() end }
end)
teardown(function() package.loaded.ssl = saved_ssl end)

describe("bookdrop_sync transport", function()
    it("sends https servers through tls.lua, with certificate checks", function()
        local net = network({ ["https://dav.example.org/dav/x"] = { code = 207, body = "ok" } })
        local code, _h, err, body = engine(net):request(cfg, "PROPFIND", "https://dav.example.org/dav/x")
        assert.is_nil(err)
        assert.equal(207, code)
        assert.equal("ok", body)
        assert.equal(1, #net.log)
        assert.equal("https", net.log[1].via)
        assert.are_not.equal("none", net.log[1].req.verify)
        if TLS.caFile() then assert.equal("peer", net.log[1].req.verify) end
    end)

    it("keeps plain http servers on socket.http, as before", function()
        local net = network({ ["http://nas.local/dav/x"] = { code = 207, body = "ok" } })
        local code = engine(net):request(
            { server = "http://nas.local/dav/", username = "me", password = "pw" },
            "PROPFIND", "http://nas.local/dav/x")
        assert.equal(207, code)
        assert.equal("http", net.log[1].via)
        assert.equal("Basic B64(me:pw)", net.log[1].auth)
    end)

    it("never lets LuaSocket follow a redirect itself", function()
        local net = network({ ["https://dav.example.org/a"] = { code = 200, body = "" } })
        local s = engine(net)
        s:request(cfg, "GET", "https://dav.example.org/a")
        s:request(cfg, "DELETE", "https://dav.example.org/a")
        for _, e in ipairs(net.log) do assert.is_false(e.req.redirect) end
    end)

    it("reports a refused certificate as such", function()
        local net = network({ ["https://dav.example.org/x"] = function()
            return nil, "certificate verify failed"
        end })
        local code, _h, err = engine(net):request(cfg, "PROPFIND", "https://dav.example.org/x")
        assert.is_nil(code)
        assert.equal("tls", L.classifyError(code, err))
    end)
end)

describe("bookdrop_sync redirects", function()
    it("follows a GET to the same server with the password", function()
        local net = network({
            ["https://dav.example.org/a"] = { code = 301, headers = { location = "/b" } },
            ["https://dav.example.org/b"] = { code = 200, body = "book" },
        })
        local code, _h, _e, body = engine(net):request(cfg, "GET", "https://dav.example.org/a")
        assert.equal(200, code)
        assert.equal("book", body)
        assert.equal(2, #net.log)
        assert.equal("Basic B64(me:pw)", net.log[2].auth)
    end)

    it("refuses a GET sent on to another server, password never sent there", function()
        local net = network({
            ["https://dav.example.org/a"] = { code = 302,
                headers = { location = "https://storage.example.net/blob?sig=1" } },
            ["https://storage.example.net/blob?sig=1"] = { code = 200, body = "book" },
        })
        local code, _h, err = engine(net):request(cfg, "GET", "https://dav.example.org/a")
        assert.is_nil(code)
        assert.equal("redirect", L.classifyError(code, err))
        assert.equal(1, #net.log)
    end)

    it("follows an http server upgrading to https on the same host", function()
        local net = network({
            ["http://nas.local/a"] = { code = 301, headers = { location = "https://nas.local/a" } },
            ["https://nas.local/a"] = { code = 200, body = "book" },
        })
        local code = engine(net):request(cfg, "GET", "http://nas.local/a")
        assert.equal(200, code)
        assert.same({ "http", "https" }, { net.log[1].via, net.log[2].via })
    end)

    it("never follows an https server to http", function()
        local net = network({
            ["https://dav.example.org/a"] = { code = 301,
                headers = { location = "http://dav.example.org/a" } },
            ["http://dav.example.org/a"] = { code = 200, body = "book" },
        })
        local code, _h, err = engine(net):request(cfg, "GET", "https://dav.example.org/a")
        assert.is_nil(code)
        assert.equal("redirect_downgrade", L.classifyError(code, err))
        assert.equal(1, #net.log)
    end)

    it("does not redirect other methods", function()
        local net = network({
            ["https://dav.example.org/a"] = { code = 301, headers = { location = "/b" } },
        })
        local code = engine(net):request(cfg, "PROPFIND", "https://dav.example.org/a")
        assert.equal(301, code)
        assert.equal(1, #net.log)
    end)

    it("stops after a few redirects", function()
        local net = network({
            ["https://dav.example.org/a"] = { code = 302, headers = { location = "/a" } },
        })
        local code, _h, err = engine(net):request(cfg, "GET", "https://dav.example.org/a")
        assert.is_nil(code)
        assert.equal("redirect", L.classifyError(code, err))
        assert.equal(L.MAX_REDIRECTS + 1, #net.log)
    end)

    it("keeps a redirect's own body out of the downloaded book", function()
        local dest = os.tmpname()
        os.remove(dest)
        assert(lfs.mkdir(dest))
        local net = network({
            ["https://dav.example.org/dav/Bookdrop/book.txt"] = { code = 302,
                headers = { location = "/dav/Bookdrop/book2.txt" },
                body = "<html>Moved</html>" },
            ["https://dav.example.org/dav/Bookdrop/book2.txt"] = { code = 200, body = "Once upon a time",
                headers = { ["content-length"] = "16" } },
        })
        local status, path = engine(net):downloadOne(cfg, "https://dav.example.org/dav/Bookdrop/",
            { name = "book.txt", size = 16 }, dest)
        assert.equal("ok", status)
        local f = assert(io.open(path, "rb")); local got = f:read("*a"); f:close()
        assert.equal("Once upon a time", got)
        os.remove(path)
        lfs.rmdir(dest)
    end)

    it("still keeps a partial book when the connection drops mid-file", function()
        local dest = os.tmpname()
        os.remove(dest)
        assert(lfs.mkdir(dest))
        local net = network({
            ["https://dav.example.org/dav/Bookdrop/book.txt"] = function(req)
                req.sink("Once upon")
                req.sink(nil, "closed")
                return nil, "closed"
            end,
        })
        local status, reason, aborts = engine(net):downloadOne(cfg, "https://dav.example.org/dav/Bookdrop/",
            { name = "book.txt", size = 16 }, dest)
        assert.equal("failed", status)
        assert.equal("incomplete", reason)
        assert.is_nil(aborts)
        lfs.rmdir(dest)
    end)
end)

describe("bookdrop_sync and a trusted certificate", function()
    it("hands the trusted certificate to tls.lua with every https request", function()
        local got
        local tls = { request = function(https, req, ssl, pin) got = pin; return https.request(req) end }
        local net = network({ ["https://dav.example.org/dav/x"] = { code = 207, body = "ok" } })
        local eng = Sync.new{ http = net.http, https = net.https, tls = tls, ltn12 = ltn12,
                              mime = mime, lfs = lfs, logic = L }
        local pin = { host = "dav.example.org", sha256 = "AA:BB" }
        local c = { server = cfg.server, username = "me", password = "pw", trusted_cert = pin }
        local code = eng:request(c, "PROPFIND", "https://dav.example.org/dav/x")
        assert.equal(207, code)
        assert.are.equal(pin, got)
    end)
end)
