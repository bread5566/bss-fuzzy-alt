// bss-panel: a small read-only web panel for the BSS bot.
//
// The bot writes its state to bss_panel_<UserId>.json in the executor workspace every 3 s.
// This server serves:
//   GET /             the panel page (index.html next to the binary, or --web <dir>)
//   GET /api/state    a JSON array with every account's state file
//   GET /icon/<id>    a game icon by Roblox asset id, fetched once through the thumbnails
//                     API and cached on disk
//
// Build: g++ -O2 -std=c++20 -pthread -o bss-panel bss-panel.cpp
// Run:   ./bss-panel [--port 8082] [--bind 0.0.0.0] [--workspace DIR] [--web DIR] [--cache DIR]

#include <arpa/inet.h>
#include <netinet/in.h>
#include <signal.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <map>
#include <mutex>
#include <set>
#include <sstream>
#include <string>
#include <thread>
#include <vector>

namespace fs = std::filesystem;

static std::string g_workspace;
static std::string g_web;
static std::string g_cache;
static std::mutex g_iconMutex;
static std::map<std::string, time_t> g_iconFailedAt; // asset id -> last failed fetch

static bool readFile(const std::string& path, std::string& out) {
    std::ifstream f(path, std::ios::binary);
    if (!f) return false;
    std::ostringstream ss;
    ss << f.rdbuf();
    out = ss.str();
    return true;
}

static void sendAll(int fd, const char* data, size_t len) {
    while (len > 0) {
        ssize_t n = send(fd, data, len, MSG_NOSIGNAL);
        if (n <= 0) return;
        data += n;
        len -= static_cast<size_t>(n);
    }
}

static void respond(int fd, int code, const char* status, const std::string& type,
                    const std::string& body, const char* cache = "no-store") {
    std::string head = "HTTP/1.1 " + std::to_string(code) + " " + status + "\r\n" +
                       "Content-Type: " + type + "\r\n" +
                       "Content-Length: " + std::to_string(body.size()) + "\r\n" +
                       "Cache-Control: " + cache + "\r\n" +
                       "Connection: close\r\n\r\n";
    sendAll(fd, head.data(), head.size());
    sendAll(fd, body.data(), body.size());
}

// Runs a program (no shell) and returns its stdout; false if it failed.
static bool runCapture(const std::vector<std::string>& args, std::string& out) {
    int pipefd[2];
    if (pipe(pipefd) != 0) return false;
    pid_t pid = fork();
    if (pid < 0) {
        close(pipefd[0]);
        close(pipefd[1]);
        return false;
    }
    if (pid == 0) {
        dup2(pipefd[1], STDOUT_FILENO);
        close(pipefd[0]);
        close(pipefd[1]);
        std::vector<char*> argv;
        for (const auto& a : args) argv.push_back(const_cast<char*>(a.c_str()));
        argv.push_back(nullptr);
        execvp(argv[0], argv.data());
        _exit(127);
    }
    close(pipefd[1]);
    char buf[65536];
    ssize_t n;
    while ((n = read(pipefd[0], buf, sizeof buf)) > 0) out.append(buf, static_cast<size_t>(n));
    close(pipefd[0]);
    int st = 0;
    waitpid(pid, &st, 0);
    return WIFEXITED(st) && WEXITSTATUS(st) == 0;
}

// Icon by asset id: the thumbnails API gives a CDN URL for the image, which is downloaded once.
static bool getIcon(const std::string& id, std::string& png) {
    const std::string path = g_cache + "/" + id + ".png";
    if (readFile(path, png) && !png.empty()) return true;

    std::lock_guard<std::mutex> lock(g_iconMutex);
    if (readFile(path, png) && !png.empty()) return true;
    auto failed = g_iconFailedAt.find(id);
    if (failed != g_iconFailedAt.end() && time(nullptr) - failed->second < 600) return false;

    std::string meta;
    const std::string api = "https://thumbnails.roblox.com/v1/assets?assetIds=" + id +
                            "&size=150x150&format=Png&isCircular=false";
    bool ok = runCapture({"curl", "-s", "-m", "10", api}, meta);
    std::string url;
    if (ok) {
        const std::string key = "\"imageUrl\":\"";
        size_t p = meta.find(key);
        if (p != std::string::npos) {
            p += key.size();
            size_t e = meta.find('"', p);
            if (e != std::string::npos) url = meta.substr(p, e - p);
        }
    }
    if (url.rfind("https://", 0) != 0) {
        g_iconFailedAt[id] = time(nullptr);
        return false;
    }
    png.clear();
    if (!runCapture({"curl", "-s", "-m", "15", "-L", url}, png) || png.size() < 8 ||
        png.compare(1, 3, "PNG") != 0) {
        g_iconFailedAt[id] = time(nullptr);
        return false;
    }
    const std::string tmp = path + ".tmp";
    {
        std::ofstream f(tmp, std::ios::binary);
        f.write(png.data(), static_cast<std::streamsize>(png.size()));
    }
    fs::rename(tmp, path);
    return true;
}

static std::string stateJson() {
    std::string out = "[";
    bool first = true;
    std::error_code ec;
    std::set<std::string> files;
    for (const auto& e : fs::directory_iterator(g_workspace, ec)) {
        const std::string name = e.path().filename().string();
        if (name.rfind("bss_panel_", 0) == 0 && name.size() > 5 &&
            name.compare(name.size() - 5, 5, ".json") == 0)
            files.insert(e.path().string());
    }
    for (const auto& path : files) {
        std::string body;
        if (!readFile(path, body) || body.empty() || body[0] != '{') continue;
        struct stat st {};
        long age = (stat(path.c_str(), &st) == 0) ? static_cast<long>(time(nullptr) - st.st_mtime) : -1;
        // The file's age goes in front, so the page can tell a stopped bot from a live one
        if (!first) out += ",";
        first = false;
        out += "{\"fileAge\":" + std::to_string(age) + "," + body.substr(1);
    }
    out += "]";
    return out;
}

static void handle(int fd) {
    std::string req;
    char buf[4096];
    while (req.find("\r\n\r\n") == std::string::npos && req.size() < 16384) {
        ssize_t n = recv(fd, buf, sizeof buf, 0);
        if (n <= 0) break;
        req.append(buf, static_cast<size_t>(n));
    }
    std::istringstream line(req.substr(0, req.find("\r\n")));
    std::string method, target;
    line >> method >> target;
    if (method != "GET" && method != "HEAD") {
        respond(fd, 405, "Method Not Allowed", "text/plain", "method not allowed\n");
        close(fd);
        return;
    }
    size_t q = target.find('?');
    if (q != std::string::npos) target.resize(q);

    if (target == "/" || target == "/index.html") {
        std::string html;
        if (readFile(g_web + "/index.html", html))
            respond(fd, 200, "OK", "text/html; charset=utf-8", html);
        else
            respond(fd, 500, "Internal Server Error", "text/plain", "index.html not found\n");
    } else if (target == "/api/state") {
        respond(fd, 200, "OK", "application/json", stateJson());
    } else if (target.rfind("/icon/", 0) == 0) {
        std::string id = target.substr(6);
        bool digits = !id.empty() && id.size() <= 20;
        for (char c : id) digits = digits && c >= '0' && c <= '9';
        std::string png;
        if (digits && getIcon(id, png))
            respond(fd, 200, "OK", "image/png", png, "public, max-age=604800");
        else
            respond(fd, 404, "Not Found", "text/plain", "no icon\n");
    } else {
        respond(fd, 404, "Not Found", "text/plain", "not found\n");
    }
    close(fd);
}

static std::string exeDir() {
    std::error_code ec;
    fs::path p = fs::read_symlink("/proc/self/exe", ec);
    return ec ? std::string(".") : p.parent_path().string();
}

int main(int argc, char** argv) {
    signal(SIGPIPE, SIG_IGN);
    const char* home = getenv("HOME");
    std::string h = home ? home : ".";
    int port = 8082;
    std::string bind = "0.0.0.0";
    g_workspace = h + "/.local/share/cordial/workspace";
    g_web = exeDir();
    g_cache = h + "/.cache/bss-panel/icons";
    for (int i = 1; i + 1 < argc; i += 2) {
        std::string k = argv[i], v = argv[i + 1];
        if (k == "--port") port = std::atoi(v.c_str());
        else if (k == "--bind") bind = v;
        else if (k == "--workspace") g_workspace = v;
        else if (k == "--web") g_web = v;
        else if (k == "--cache") g_cache = v;
    }
    std::error_code ec;
    fs::create_directories(g_cache, ec);

    int srv = socket(AF_INET, SOCK_STREAM, 0);
    int one = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    sockaddr_in addr {};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<uint16_t>(port));
    if (inet_pton(AF_INET, bind.c_str(), &addr.sin_addr) != 1) {
        std::fprintf(stderr, "bad --bind address: %s\n", bind.c_str());
        return 1;
    }
    if (::bind(srv, reinterpret_cast<sockaddr*>(&addr), sizeof addr) != 0 || listen(srv, 64) != 0) {
        std::fprintf(stderr, "cannot listen on %s:%d: %s\n", bind.c_str(), port, std::strerror(errno));
        return 1;
    }
    std::fprintf(stderr, "bss-panel on http://%s:%d (workspace %s)\n", bind.c_str(), port, g_workspace.c_str());
    for (;;) {
        int fd = accept(srv, nullptr, nullptr);
        if (fd < 0) continue;
        timeval tv {10, 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof tv);
        std::thread(handle, fd).detach();
    }
}
