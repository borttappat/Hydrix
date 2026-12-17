#include <hyprland/src/plugins/PluginAPI.hpp>
#include <hyprland/src/plugins/HookSystem.hpp>
#include <hyprland/src/managers/SeatManager.hpp>
#include <hyprland/src/protocols/core/DataDevice.hpp>
#include <hyprland/src/protocols/PrimarySelection.hpp>
#include <hyprland/src/protocols/DataDeviceWlr.hpp>
#include <hyprland/src/protocols/ExtDataDevice.hpp>
#include <hyprland/src/protocols/core/Compositor.hpp>
#include <hyprland/src/protocols/XDGShell.hpp>
#include <hyprland/src/Compositor.hpp>
#include <hyprland/src/event/EventBus.hpp>

#include <hyprland/src/helpers/varlist/VarList.hpp>
#if __has_include(<hyprland/src/desktop/state/WindowState.hpp>)
#include <hyprland/src/desktop/state/WindowState.hpp>
#define CLIPGUARD_WINDOWS() Desktop::windowState()->windows() // Hyprland 0.56+
#else
#define CLIPGUARD_WINDOWS() g_pCompositor->m_windows
#endif
// Hyprland 0.57 split CWindow into a backend and controllers (metadata, fullscreen policy)
// and moved hyprctl commands to IPC::Socket1.
#if __has_include(<hyprland/src/desktop/view/window/Window.hpp>)
#define CLIPGUARD_057 1
#include <hyprland/src/desktop/view/window/Window.hpp>
#include <hyprland/src/desktop/view/window/WindowBackend.hpp>
#include <hyprland/src/desktop/view/window/WindowMetadata.hpp>
#include <hyprland/src/desktop/view/window/WindowFullscreenPolicy.hpp>
#include <hyprland/src/desktop/view/window/WindowPresentation.hpp>
#include <hyprland/src/desktop/rule/windowRule/WindowRuleApplicator.hpp>
#include <hyprland/src/ipc/s1/S1.hpp>
using CgFormat = IPC::Socket1::eOutputFormat;
#define CG_FORMAT_NORMAL IPC::Socket1::FORMAT_NORMAL
#else
using CgFormat = eHyprCtlOutputFormat;
#define CG_FORMAT_NORMAL eHyprCtlOutputFormat::FORMAT_NORMAL
#endif
#include <wayland-server-core.h>
#include <cstring>
#include <unordered_map>
#include <string>
#include <atomic>
#include <array>
#include <cstdio>
#include <cctype>
#include <format>
#include <ctime>
#include <sys/time.h>

static HANDLE                                      s_handle = nullptr;
static std::unordered_map<wl_client*, std::string>  s_clientGroup;
static std::unordered_map<pid_t, std::string>       s_pidGroup;
static std::string                                  s_selSourceGroup  = "host";
static std::string                                  s_priSourceGroup  = "host";
static std::string                                  s_selTargetGroup  = "host";
static std::string                                  s_priTargetGroup  = "host";
static bool                                         s_selTargetLocked = false;
static bool                                         s_priTargetLocked = false;

// One-shot cross-VM transfer: armed by `hyprctl clipguard bridge` while the
// source VM is focused, consumed by the first delivery to a different
// non-host group, or lazily expired after BRIDGE_TIMEOUT_MS.
static constexpr uint64_t BRIDGE_TIMEOUT_MS = 20000;
static bool                                         s_selBridgeArmed = false;
static std::string                                  s_selBridgeSourceGroup;
static uint64_t                                     s_selBridgeArmedAtMs = 0;
static bool                                         s_priBridgeArmed = false;
static std::string                                  s_priBridgeSourceGroup;
static uint64_t                                     s_priBridgeArmedAtMs = 0;

struct HookStats {
    std::atomic<uint64_t> allowed{0};
    std::atomic<uint64_t> blocked{0};
};
static HookStats s_statsData, s_statsPri, s_statsWlr, s_statsExt;

static std::string nowTimestamp() {
    struct timeval tv;
    gettimeofday(&tv, nullptr);
    struct tm tm;
    localtime_r(&tv.tv_sec, &tm);
    char buf[32];
    snprintf(buf, sizeof(buf), "%02d:%02d:%02d.%03ld",
             tm.tm_hour, tm.tm_min, tm.tm_sec, tv.tv_usec / 1000);
    return buf;
}

static uint64_t nowMonoMs() {
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (uint64_t)ts.tv_sec * 1000 + (uint64_t)ts.tv_nsec / 1000000;
}

struct EventEntry {
    uint64_t    seq;
    std::string ts;
    std::string hook;
    std::string srcGroup;
    std::string dstGroup;
    pid_t       dstPid;
    bool        allowed;
};
static std::array<EventEntry, 256> s_eventLog;
static std::atomic<uint64_t>       s_eventIdx{0};

static void logEvent(const std::string& hook, const std::string& src, const std::string& dst, pid_t pid, bool allowed) {
    auto seq = s_eventIdx.fetch_add(1);
    s_eventLog[seq % s_eventLog.size()] = {seq, nowTimestamp(), hook, src, dst, pid, allowed};
}

// Window titles (and therefore group names, derived from a `[group] ` title
// prefix) are attacker-controlled from inside a VM, so anything derived from
// them needs escaping before landing in hand-built JSON debug output.
static std::string jsonEscape(const std::string& s) {
    std::string out;
    out.reserve(s.size());
    for (char c : s) {
        switch (c) {
            case '"':  out += "\\\""; break;
            case '\\': out += "\\\\"; break;
            case '\n': out += "\\n"; break;
            default:   out += c;
        }
    }
    return out;
}

static CHyprSignalListener s_windowOpenListener;
static CHyprSignalListener s_windowOpenEarlyListener;
static CHyprSignalListener s_windowTitleListener;
static CHyprSignalListener s_windowCloseListener;

static WP<IDataSource>     s_lastSelWP;
static WP<IDataSource>     s_lastPriWP;

static CFunctionHook*      s_hookDataSend    = nullptr;
static CFunctionHook*      s_hookPriSend     = nullptr;
static CFunctionHook*      s_hookWlrSend     = nullptr;
static CFunctionHook*      s_hookExtSend     = nullptr;
static CFunctionHook*      s_hookExtInit     = nullptr;
static CFunctionHook*      s_hookWlrInit     = nullptr;

static std::string extractVmGroup(const std::string& title) {
    if (title.size() < 3 || title[0] != '[')
        return "host";
    auto end = title.find(']', 1);
    if (end == std::string::npos || end == 1)
        return "host";
    return title.substr(1, end - 1);
}

// libvirt guests (virt-manager/virt-viewer SPICE console windows) have no
// waypipe --title-prefix equivalent, so unlike microVMs they can't be tagged
// via a "[group] " title prefix. Their window class is stable instead (NixOS
// wrapProgram yields class ".virt-manager-wrapped"/".virt-viewer-wrapped").
// Without this, these windows fall through to extractVmGroup's "host"
// default and become an unrestricted bridge between otherwise-isolated
// microVM clipboard groups (any group -> host is always allowed, and
// host -> any group is allowed for whatever's focused).
static bool isLibvirtViewerClass(const std::string& cls) {
    return cls.find("virt-manager")  != std::string::npos
        || cls.find("virt-viewer")   != std::string::npos
        || cls.find("remote-viewer") != std::string::npos;
}

static pid_t getPid(wl_client* cl);
static wl_client* clientFromWindow(PHLWINDOW w);
static std::string vmGroupFromProcess(pid_t pid);
static std::string vmGroupFromCmdline(pid_t pid);
static pid_t       getPpid(pid_t pid);

static const std::string& windowClass(PHLWINDOW w) {
#ifdef CLIPGUARD_057
    return w->metadata().appID();
#else
    return w->m_class;
#endif
}

static const std::string& windowTitle(PHLWINDOW w) {
#ifdef CLIPGUARD_057
    return w->metadata().title();
#else
    return w->m_title;
#endif
}

static std::string classifyWindow(PHLWINDOW w) {
    // A VM window's group comes from its host waypipe process; its title is VM-controlled.
    if (auto g = vmGroupFromProcess(getPid(clientFromWindow(w))); !g.empty())
        return g;
    if (isLibvirtViewerClass(windowClass(w)))
        return "libvirt";
    return extractVmGroup(windowTitle(w));
}

// waypipe's client serves each forwarded application from a "client-conn" child whose
// command line has no --secctx; the flag is on its parent.
static std::string vmGroupFromProcess(pid_t pid) {
    if (auto g = vmGroupFromCmdline(pid); !g.empty())
        return g;
    pid_t ppid = getPpid(pid);
    return ppid > 1 ? vmGroupFromCmdline(ppid) : "";
}

static pid_t getPid(wl_client* cl) {
    pid_t pid = 0;
    if (cl)
        wl_client_get_credentials(cl, &pid, nullptr, nullptr);
    return pid;
}

static pid_t getPpid(pid_t pid) {
    if (pid <= 0)
        return 0;
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/stat", pid);
    FILE* f = fopen(path, "r");
    if (!f)
        return 0;
    pid_t ppid = 0;
    char buf[4096];
    if (fgets(buf, sizeof(buf), f)) {
        char* p = strrchr(buf, ')');
        if (p) {
            char state;
            sscanf(p + 2, "%c %d", &state, &ppid);
        }
    }
    fclose(f);
    return ppid;
}

// VM applications reach Hyprland through the host's per-VM waypipe client, which the host
// starts with --title-prefix "[<key>] " (theming/wm/hyprland/waypipe.nix). That process, not
// anything the VM sends, names the group, so it holds for windowless clients too.
static std::string vmGroupFromCmdline(pid_t pid) {
    if (pid <= 0)
        return "";
    char path[64];
    snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
    FILE* f = fopen(path, "rb");
    if (!f)
        return "";
    std::string cmdline;
    char        buf[4096];
    size_t      n;
    while ((n = fread(buf, 1, sizeof(buf), f)) > 0 && cmdline.size() < 65536)
        cmdline.append(buf, n);
    fclose(f);

    std::string prev;
    size_t      start = 0;
    while (start < cmdline.size()) {
        size_t      end = cmdline.find('\0', start);
        std::string arg = cmdline.substr(start, end == std::string::npos ? std::string::npos : end - start);
        // `--title-prefix "[<key>] "` (current) or `--secctx hydrix-<key>` (older listeners).
        std::string key;
        if (prev == "--title-prefix" && arg.size() > 3 && arg[0] == '[' && arg.back() == ' ' && arg[arg.size() - 2] == ']')
            key = arg.substr(1, arg.size() - 3);
        else if (prev == "--secctx" && arg.rfind("hydrix-", 0) == 0)
            key = arg.substr(7);
        if (!key.empty()) {
            for (char c : key)
                if (!(std::islower((unsigned char)c) || std::isdigit((unsigned char)c) || c == '-'))
                    return "";
            return key;
        }
        prev = arg;
        if (end == std::string::npos)
            break;
        start = end + 1;
    }
    return "";
}

static wl_client* clientFromWindow(PHLWINDOW w) {
    if (!w)
        return nullptr;
#ifdef CLIPGUARD_057
    if (auto surf = w->backend().surface())
        return surf->client();
#else
    auto xdg = w->m_xdgSurface.lock();
    if (xdg) {
        auto surf = xdg->m_surface.lock();
        if (surf)
            return surf->client();
    }
#endif
    return nullptr;
}

// A PID's s_pidGroup entry must not outlive the process it was recorded
// for: PIDs get reused (fast, inside a VM's small PID space, especially
// under the churn of repeatedly launching/killing headless clients like
// clip-test), and a stale entry would silently hand an unrelated new
// client someone else's group. Every client we ever cache a group for
// (windowed or, via the PID/PPID fallback below, headless) gets a real
// Wayland client-destroy listener that invalidates its own s_pidGroup[pid]
// entry (only if still unchanged since we wrote it) the moment it exits.
// The ppid entry is deliberately left alone here: it identifies a longer-
// lived shared parent process (not itself a wl_client), not this specific
// child, and other live children of the same parent still need it valid.
struct ClientCleanup {
    wl_listener listener;
    wl_client*  client;
    pid_t       pid;
    std::string group;
};
static std::unordered_map<wl_client*, ClientCleanup*> s_cleanupListeners;

static void onClientDestroy(wl_listener* listener, void*) {
    ClientCleanup* cc = wl_container_of(listener, cc, listener);
    s_clientGroup.erase(cc->client);
    if (cc->pid > 0) {
        auto it = s_pidGroup.find(cc->pid);
        if (it != s_pidGroup.end() && it->second == cc->group)
            s_pidGroup.erase(it);
    }
    s_cleanupListeners.erase(cc->client);
    delete cc;
}

static void trackClientForCleanup(wl_client* cl, pid_t pid, const std::string& group) {
    if (!cl)
        return;
    auto existing = s_cleanupListeners.find(cl);
    if (existing != s_cleanupListeners.end()) {
        // Re-tagged (e.g. title changed) -- keep the listener, refresh what
        // it invalidates on destroy so it matches the client's current group.
        existing->second->pid   = pid;
        existing->second->group = group;
        return;
    }
    auto* cc            = new ClientCleanup{{}, cl, pid, group};
    cc->listener.notify = onClientDestroy;
    wl_client_add_destroy_listener(cl, &cc->listener);
    s_cleanupListeners[cl] = cc;
}

static void tagClient(wl_client* cl, const std::string& group) {
    s_clientGroup[cl] = group;
    pid_t pid = group != "host" ? getPid(cl) : 0;
    // Every cached client gets a destroy listener: a stale entry would hand its group to
    // the next client allocated at the same address.
    trackClientForCleanup(cl, pid, group);
    if (pid > 0) {
        s_pidGroup[pid] = group;
        pid_t ppid = getPpid(pid);
        if (ppid > 1)
            s_pidGroup[ppid] = group;
    }
}

// VM windows, identified by process like clipboard groups (titles may be absent or late):
// they may not fullscreen, maximize or activate themselves, and get tags the config's rules
// (no_shortcuts_inhibit) and the border daemon key on. Static title rules cannot see a
// window without a title; these bits are checked on every later client request.
static void onWindowOpenEarly(PHLWINDOW w) {
    if (!w)
        return;
    auto g = vmGroupFromProcess(getPid(clientFromWindow(w)));
    if (g.empty())
        return;
#ifdef CLIPGUARD_057
    // openEarly comes after the static rules set the window's request suppression, which
    // is private now: fullscreen requests go through the fullscreen policy, and activation
    // through focus_on_activate, which CWindow::activate checks first (as setprop does).
    w->fullscreenPolicy().setRequestSuppression({.fullscreen = true, .maximize = true, .fullscreenOutput = true});
    w->m_ruleApplicator->focusOnActivateOverride(Desktop::Types::COverridableVar<bool>(false, Desktop::Types::PRIORITY_SET_PROP));
    // A Lua config's dispatch takes Lua, so tag the window directly (what the tag
    // dispatcher does).
    bool tagged = w->m_ruleApplicator->m_tagKeeper.applyTag("+hydrix-vm");
    tagged      = w->m_ruleApplicator->m_tagKeeper.applyTag("+vm-" + g) || tagged;
    if (tagged) {
        w->m_ruleApplicator->propertiesChanged(Desktop::Rule::RULE_PROP_TAG);
        w->presentation().refreshValues();
    }
#else
    w->m_suppressedEvents |= Desktop::View::SUPPRESS_FULLSCREEN | Desktop::View::SUPPRESS_MAXIMIZE | Desktop::View::SUPPRESS_ACTIVATE |
        Desktop::View::SUPPRESS_ACTIVATE_FOCUSONLY | Desktop::View::SUPPRESS_FULLSCREEN_OUTPUT;
    const auto addr = std::format("address:0x{:x}", (uintptr_t)w.get());
    HyprlandAPI::invokeHyprctlCommand("dispatch", "tagwindow +hydrix-vm " + addr);
    HyprlandAPI::invokeHyprctlCommand("dispatch", "tagwindow +vm-" + g + " " + addr);
#endif
}

static void onWindowOpen(PHLWINDOW w) {
    if (!w)
        return;
    auto* cl = clientFromWindow(w);
    if (!cl)
        return;
    tagClient(cl, classifyWindow(w));
}

static void onWindowTitle(PHLWINDOW w) {
    if (!w)
        return;
    auto* cl = clientFromWindow(w);
    if (!cl)
        return;
    tagClient(cl, classifyWindow(w));
}

static void onWindowClose(PHLWINDOW w) {
    if (!w)
        return;
    auto* cl = clientFromWindow(w);
    if (cl)
        s_clientGroup.erase(cl);
}

static std::string groupForClient(wl_client* cl) {
    if (!cl)
        return "host";
    auto it = s_clientGroup.find(cl);
    if (it != s_clientGroup.end())
        return it->second;
    pid_t pid = getPid(cl);
    if (auto g = vmGroupFromProcess(pid); !g.empty()) {
        s_clientGroup[cl] = g;
        trackClientForCleanup(cl, 0, g);
        return g;
    }
    if (pid > 0) {
        auto pit = s_pidGroup.find(pid);
        if (pit != s_pidGroup.end()) {
            s_clientGroup[cl] = pit->second;
            trackClientForCleanup(cl, pid, pit->second);
            return pit->second;
        }
        pid_t ppid = getPpid(pid);
        if (ppid > 1) {
            auto ppit = s_pidGroup.find(ppid);
            if (ppit != s_pidGroup.end()) {
                s_clientGroup[cl] = ppit->second;
                // Matched via the parent's pid, not this client's own --
                // nothing of this client's own is in s_pidGroup to invalidate.
                trackClientForCleanup(cl, 0, ppit->second);
                return ppit->second;
            }
        }
    }
    return "host";
}

static std::string groupForRecipient(wl_client* cl) {
    if (!cl)
        return "unknown";
    auto it = s_clientGroup.find(cl);
    if (it != s_clientGroup.end())
        return it->second;
    pid_t pid = getPid(cl);
    if (auto g = vmGroupFromProcess(pid); !g.empty()) {
        s_clientGroup[cl] = g;
        trackClientForCleanup(cl, 0, g);
        return g;
    }
    if (pid > 0) {
        auto pit = s_pidGroup.find(pid);
        if (pit != s_pidGroup.end()) {
            s_clientGroup[cl] = pit->second;
            trackClientForCleanup(cl, pid, pit->second);
            return pit->second;
        }
        pid_t ppid = getPpid(pid);
        if (ppid > 1) {
            auto ppit = s_pidGroup.find(ppid);
            if (ppit != s_pidGroup.end()) {
                s_clientGroup[cl] = ppit->second;
                trackClientForCleanup(cl, 0, ppit->second);
                return ppit->second;
            }
        }
    }
    return "unknown";
}

static wl_client* currentFocusClient() {
    auto surf = g_pSeatManager->m_state.keyboardFocus.lock();
    return surf ? surf->client() : nullptr;
}

static std::string groupFromKeyboardFocus() {
    return groupForClient(currentFocusClient());
}

static std::string groupForSource(SP<IDataSource> src, const std::string& cached) {
    if (!src)
        return cached;

    auto* raw = src.get();

    if (auto* s = dynamic_cast<CWLDataSourceResource*>(raw)) {
        auto dev = s->m_device.lock();
        if (dev)
            return groupForClient(dev->client());
    }
    if (auto* s = dynamic_cast<CPrimarySelectionSource*>(raw)) {
        auto dev = s->m_device.lock();
        if (dev)
            return groupForClient(dev->client());
    }
    if (auto* s = dynamic_cast<CWLRDataSource*>(raw)) {
        auto dev = s->m_device.lock();
        if (dev)
            return groupForClient(dev->client());
    }
    if (auto* s = dynamic_cast<CExtDataSource*>(raw)) {
        auto dev = s->m_device.lock();
        if (dev)
            return groupForClient(dev->client());
    }

    return cached;
}

// Client that actually called set_selection for this source, as opposed to
// whichever client currently holds keyboard focus (see seedSelSource).
static wl_client* clientForSource(SP<IDataSource> src) {
    if (!src)
        return nullptr;

    auto* raw = src.get();

    if (auto* s = dynamic_cast<CWLDataSourceResource*>(raw)) {
        auto dev = s->m_device.lock();
        return dev ? dev->client() : nullptr;
    }
    if (auto* s = dynamic_cast<CPrimarySelectionSource*>(raw)) {
        auto dev = s->m_device.lock();
        return dev ? dev->client() : nullptr;
    }
    if (auto* s = dynamic_cast<CWLRDataSource*>(raw)) {
        auto dev = s->m_device.lock();
        return dev ? dev->client() : nullptr;
    }
    if (auto* s = dynamic_cast<CExtDataSource*>(raw)) {
        auto dev = s->m_device.lock();
        return dev ? dev->client() : nullptr;
    }

    return nullptr;
}

// A copy is either:
//   - self-triggered: the copying client IS the focused client (a normal host
//     app doing Ctrl+C). The intended VM isn't known yet, it's whichever window
//     gets focused next, so delivery keeps following live focus.
//   - out-of-band: the copying client is headless/background and some other
//     window already has focus (e.g. vault-pick invoked while a VM terminal is
//     focused). That focused VM is the intended target, so lock it in now and
//     don't let it replay to windows focused later.
static void seedSelSource(SP<IDataSource> sel) {
    auto prev = s_lastSelWP.lock();
    if (sel != prev) {
        s_lastSelWP = sel;
        wl_client* focusCl = currentFocusClient();
        wl_client* srcCl   = clientForSource(sel);
        s_selSourceGroup  = groupForClient(focusCl);
        s_selTargetLocked = srcCl != nullptr && srcCl != focusCl;
        if (s_selTargetLocked)
            s_selTargetGroup = s_selSourceGroup;
    }
}

static void seedPriSource(SP<IDataSource> sel) {
    auto prev = s_lastPriWP.lock();
    if (sel != prev) {
        s_lastPriWP = sel;
        wl_client* focusCl = currentFocusClient();
        wl_client* srcCl   = clientForSource(sel);
        s_priSourceGroup  = groupForClient(focusCl);
        s_priTargetLocked = srcCl != nullptr && srcCl != focusCl;
        if (s_priTargetLocked)
            s_priTargetGroup = s_priSourceGroup;
    }
}

static std::string effectiveTarget(bool locked, const std::string& lockedGroup) {
    return locked ? lockedGroup : groupFromKeyboardFocus();
}

static bool shouldAllow(const std::string& srcGroup, const std::string& dstGroup, const std::string& targetGroup) {
    if (srcGroup == dstGroup) return true;
    if (dstGroup == "host") return true;
    if (srcGroup == "host") return dstGroup == targetGroup;
    return false;
}

// Bridge only ever needs to be checked in shouldAllow()'s final (VM-A -> VM-B)
// branch: srcGroup can never be "host" there, so there's no overlap with the
// host-sourced target-lock logic above and no need to touch it.
static bool bridgeApplies(const std::string& srcGroup, const std::string& dstGroup,
                           bool armed, bool expired, const std::string& bridgeGroup) {
    if (!armed || expired) return false;
    if (srcGroup != bridgeGroup) return false; // clipboard moved on since arming
    if (dstGroup == "host") return false;      // already unconditionally allowed
    if (dstGroup == bridgeGroup) return false; // same-group already allowed
    return true;
}

// Deliberately restricted to the two focus-gated hooks (interactive
// wl_data_device / primary-selection): CDataDeviceWLRProtocol and
// CExtDataDeviceProtocol broadcast to every bound client with no focus
// gating, so wiring the bridge into those would let a background
// data-control client in an unrelated VM consume the grant unattended.
static bool consumeBridgeIfApplicable(bool& armed, std::string& bridgeGroup, uint64_t armedAtMs,
                                       const std::string& srcGroup, const std::string& dstGroup) {
    if (!armed) return false;
    bool expired = (nowMonoMs() - armedAtMs) > BRIDGE_TIMEOUT_MS;
    if (expired) {
        armed = false;
        return false;
    }
    if (!bridgeApplies(srcGroup, dstGroup, armed, expired, bridgeGroup)) return false;
    armed = false; // consume-once
    return true;
}

static void expireBridgesIfNeeded() {
    uint64_t now = nowMonoMs();
    if (s_selBridgeArmed && now - s_selBridgeArmedAtMs > BRIDGE_TIMEOUT_MS) {
        s_selBridgeArmed = false;
        logEvent("bridge-expire", s_selBridgeSourceGroup, "-", 0, false);
    }
    if (s_priBridgeArmed && now - s_priBridgeArmedAtMs > BRIDGE_TIMEOUT_MS) {
        s_priBridgeArmed = false;
        logEvent("bridge-expire", s_priBridgeSourceGroup, "-", 0, false);
    }
}

// Arms only if the focused client's group matches the clipboard's live
// source group right now, so firing the keybind without having actually
// copied something from the focused VM fails cleanly instead of arming
// stale/garbage state.
static bool armBridgeTrack(bool& armed, std::string& bridgeGroup, uint64_t& armedAtMs,
                            const std::string& liveSourceGroup) {
    std::string focusGroup = groupFromKeyboardFocus();
    if (focusGroup == "host") return false;
    if (liveSourceGroup != focusGroup) return false;
    armed      = true;
    bridgeGroup = focusGroup;
    armedAtMs   = nowMonoMs();
    return true;
}

static std::string handleBridgeArm(CgFormat fmt) {
    bool selWasArmed = s_selBridgeArmed, priWasArmed = s_priBridgeArmed;

    bool selArmed = armBridgeTrack(s_selBridgeArmed, s_selBridgeSourceGroup, s_selBridgeArmedAtMs, s_selSourceGroup);
    bool priArmed = armBridgeTrack(s_priBridgeArmed, s_priBridgeSourceGroup, s_priBridgeArmedAtMs, s_priSourceGroup);

    bool armed        = selArmed || priArmed;
    bool alreadyArmed = (selArmed && selWasArmed) || (priArmed && priWasArmed);
    std::string group = selArmed ? s_selBridgeSourceGroup : (priArmed ? s_priBridgeSourceGroup : "");

    logEvent("bridge-arm", group.empty() ? "-" : group, "-", 0, armed);

    if (fmt == CG_FORMAT_NORMAL) {
        if (!armed)
            return "clip-guard bridge: nothing to bridge (focused window isn't the source of the current clipboard)\n";
        return "clip-guard bridge: armed from '" + group + "'"
             + (alreadyArmed ? " (was already armed, timer refreshed)" : "")
             + ", expires in " + std::to_string(BRIDGE_TIMEOUT_MS / 1000) + "s\n";
    }
    return std::string("{\"armed\":") + (armed ? "true" : "false")
         + ",\"group\":\"" + jsonEscape(group) + "\""
         + ",\"alreadyArmed\":" + (alreadyArmed ? "true" : "false")
         + ",\"timeoutMs\":" + std::to_string(BRIDGE_TIMEOUT_MS) + "}";
}

// Hook: CWLDataDeviceProtocol::sendSelectionToDevice(SP<IDataDevice>, SP<IDataSource>)
typedef void (*tSendSelData)(void*, SP<IDataDevice>, SP<IDataSource>);
static void hkSendSelectionToDevice(void* thisptr, SP<IDataDevice> dev, SP<IDataSource> sel) {
    auto wlDev = dev->getWayland();
    if (wlDev) {
        seedSelSource(sel);
        auto* cl = wlDev->client();
        std::string dstGroup = groupForRecipient(cl);
        std::string srcGroup = groupForSource(sel, s_selSourceGroup);
        s_selSourceGroup = srcGroup;

        bool allowed = shouldAllow(srcGroup, dstGroup, effectiveTarget(s_selTargetLocked, s_selTargetGroup));
        bool bridged = !allowed && consumeBridgeIfApplicable(s_selBridgeArmed, s_selBridgeSourceGroup,
                                                               s_selBridgeArmedAtMs, srcGroup, dstGroup);
        if (!allowed && !bridged) {
            s_statsData.blocked++;
            logEvent("data", srcGroup, dstGroup, getPid(cl), false);
            // An empty selection, not silence: a reader waiting on this device
            // (wl-paste's focus surface) gets its answer at once.
            ((tSendSelData)s_hookDataSend->m_original)(thisptr, dev, nullptr);
            return;
        }
        if (bridged)
            logEvent("bridge-used", srcGroup, dstGroup, getPid(cl), true);
        s_statsData.allowed++;
        logEvent("data", srcGroup, dstGroup, getPid(cl), true);
    }

    auto orig = (tSendSelData)s_hookDataSend->m_original;
    orig(thisptr, dev, sel);
}

// Hook: CPrimarySelectionProtocol::sendSelectionToDevice(SP<CPrimarySelectionDevice>, SP<IDataSource>)
typedef void (*tSendPriSel)(void*, SP<CPrimarySelectionDevice>, SP<IDataSource>);
static void hkSendPrimarySelectionToDevice(void* thisptr, SP<CPrimarySelectionDevice> dev, SP<IDataSource> sel) {
    if (dev) {
        seedPriSource(sel);
        auto* cl = dev->client();
        std::string dstGroup = groupForRecipient(cl);
        std::string srcGroup = groupForSource(sel, s_priSourceGroup);
        s_priSourceGroup = srcGroup;

        bool allowed = shouldAllow(srcGroup, dstGroup, effectiveTarget(s_priTargetLocked, s_priTargetGroup));
        bool bridged = !allowed && consumeBridgeIfApplicable(s_priBridgeArmed, s_priBridgeSourceGroup,
                                                               s_priBridgeArmedAtMs, srcGroup, dstGroup);
        if (!allowed && !bridged) {
            s_statsPri.blocked++;
            logEvent("pri", srcGroup, dstGroup, getPid(cl), false);
            ((tSendPriSel)s_hookPriSend->m_original)(thisptr, dev, nullptr);
            return;
        }
        if (bridged)
            logEvent("bridge-used", srcGroup, dstGroup, getPid(cl), true);
        s_statsPri.allowed++;
        logEvent("pri", srcGroup, dstGroup, getPid(cl), true);
    }

    auto orig = (tSendPriSel)s_hookPriSend->m_original;
    orig(thisptr, dev, sel);
}

// Hook: CDataDeviceWLRProtocol::sendSelectionToDevice(SP<CWLRDataDevice>, SP<IDataSource>, bool)
typedef void (*tSendWlrSel)(void*, SP<CWLRDataDevice>, SP<IDataSource>, bool);
static void hkSendWlrSelectionToDevice(void* thisptr, SP<CWLRDataDevice> dev, SP<IDataSource> sel, bool primary) {
    if (dev) {
        if (primary) seedPriSource(sel); else seedSelSource(sel);
        auto* cl = dev->client();
        std::string dstGroup = groupForRecipient(cl);
        std::string targetGroup = effectiveTarget(primary ? s_priTargetLocked : s_selTargetLocked,
                                                   primary ? s_priTargetGroup : s_selTargetGroup);
        std::string srcGroup = groupForSource(sel, primary ? s_priSourceGroup : s_selSourceGroup);
        (primary ? s_priSourceGroup : s_selSourceGroup) = srcGroup;

        if (!shouldAllow(srcGroup, dstGroup, targetGroup)) {
            s_statsWlr.blocked++;
            logEvent("wlr", srcGroup, dstGroup, getPid(cl), false);
            return;
        }
        s_statsWlr.allowed++;
        logEvent("wlr", srcGroup, dstGroup, getPid(cl), true);
    }

    auto orig = (tSendWlrSel)s_hookWlrSend->m_original;
    orig(thisptr, dev, sel, primary);
}

// Hook: CExtDataDeviceProtocol::sendSelectionToDevice(SP<CExtDataDevice>, SP<IDataSource>, bool)
typedef void (*tSendExtSel)(void*, SP<CExtDataDevice>, SP<IDataSource>, bool);
static void hkSendExtSelectionToDevice(void* thisptr, SP<CExtDataDevice> dev, SP<IDataSource> sel, bool primary) {
    if (dev) {
        if (primary) seedPriSource(sel); else seedSelSource(sel);
        auto* cl = dev->client();
        std::string dstGroup = groupForRecipient(cl);
        std::string targetGroup = effectiveTarget(primary ? s_priTargetLocked : s_selTargetLocked,
                                                   primary ? s_priTargetGroup : s_selTargetGroup);
        std::string srcGroup = groupForSource(sel, primary ? s_priSourceGroup : s_selSourceGroup);
        (primary ? s_priSourceGroup : s_selSourceGroup) = srcGroup;

        if (!shouldAllow(srcGroup, dstGroup, targetGroup)) {
            s_statsExt.blocked++;
            logEvent("ext", srcGroup, dstGroup, getPid(cl), false);
            return;
        }
        s_statsExt.allowed++;
        logEvent("ext", srcGroup, dstGroup, getPid(cl), true);
    }

    auto orig = (tSendExtSel)s_hookExtSend->m_original;
    orig(thisptr, dev, sel, primary);
}

// Hook: CExtDataDevice::sendInitialSelections() — bypasses sendSelectionToDevice
typedef void (*tSendInitial)(void*);
static void hkExtSendInitialSelections(void* thisptr) {
    auto* self = reinterpret_cast<CExtDataDevice*>(thisptr);
    auto* cl = self->client();
    std::string dstGroup = groupForRecipient(cl);

    if (shouldAllow(s_selSourceGroup, dstGroup, effectiveTarget(s_selTargetLocked, s_selTargetGroup)) &&
        shouldAllow(s_priSourceGroup, dstGroup, effectiveTarget(s_priTargetLocked, s_priTargetGroup))) {
        logEvent("ext-init", s_selSourceGroup, dstGroup, getPid(cl), true);
        auto orig = (tSendInitial)s_hookExtInit->m_original;
        orig(thisptr);
        return;
    }
    s_statsExt.blocked++;
    logEvent("ext-init", s_selSourceGroup, dstGroup, getPid(cl), false);
}

// Hook: CWLRDataDevice::sendInitialSelections() — bypasses sendSelectionToDevice
static void hkWlrSendInitialSelections(void* thisptr) {
    auto* self = reinterpret_cast<CWLRDataDevice*>(thisptr);
    auto* cl = self->client();
    std::string dstGroup = groupForRecipient(cl);

    if (shouldAllow(s_selSourceGroup, dstGroup, effectiveTarget(s_selTargetLocked, s_selTargetGroup)) &&
        shouldAllow(s_priSourceGroup, dstGroup, effectiveTarget(s_priTargetLocked, s_priTargetGroup))) {
        logEvent("wlr-init", s_selSourceGroup, dstGroup, getPid(cl), true);
        auto orig = (tSendInitial)s_hookWlrInit->m_original;
        orig(thisptr);
        return;
    }
    s_statsWlr.blocked++;
    logEvent("wlr-init", s_selSourceGroup, dstGroup, getPid(cl), false);
}

static std::string bridgeLine(bool armed, const std::string& grp, uint64_t armedAtMs) {
    if (!armed) return "disarmed";
    uint64_t left = BRIDGE_TIMEOUT_MS - (nowMonoMs() - armedAtMs);
    return "armed from " + grp + ", " + std::to_string(left) + "ms left";
}

// Full ring-buffer contents as a JSON array, newest first, each entry
// carrying the monotonic `seq` so a polling client (clip-monitor-host) can
// print only what's new since its last poll instead of the whole backlog.
static std::string eventsToJson() {
    std::string out = "[";
    uint64_t idx = s_eventIdx.load();
    uint64_t count = std::min(idx, (uint64_t)s_eventLog.size());
    for (uint64_t i = 0; i < count; i++) {
        auto& e = s_eventLog[(idx - 1 - i) % s_eventLog.size()];
        if (i) out += ",";
        out += "{\"seq\":" + std::to_string(e.seq)
             + ",\"ts\":\"" + jsonEscape(e.ts) + "\""
             + ",\"hook\":\"" + jsonEscape(e.hook) + "\""
             + ",\"src\":\"" + jsonEscape(e.srcGroup) + "\""
             + ",\"dst\":\"" + jsonEscape(e.dstGroup) + "\""
             + ",\"pid\":" + std::to_string(e.dstPid)
             + ",\"allowed\":" + (e.allowed ? "true" : "false") + "}";
    }
    out += "]";
    return out;
}

static std::string handleStatusDump(CgFormat fmt) {
    std::string out;

    expireBridgesIfNeeded();

    uint64_t totalBlocked = s_statsData.blocked + s_statsPri.blocked + s_statsWlr.blocked + s_statsExt.blocked;
    uint64_t totalAllowed = s_statsData.allowed + s_statsPri.allowed + s_statsWlr.allowed + s_statsExt.allowed;

    if (fmt == CG_FORMAT_NORMAL) {
        out = "clip-guard status\n";
        out += "  selection source: " + s_selSourceGroup + " (target: "
             + (s_selTargetLocked ? s_selTargetGroup + ", locked" : "live focus, chasing") + ")\n";
        out += "  primary source:   " + s_priSourceGroup + " (target: "
             + (s_priTargetLocked ? s_priTargetGroup + ", locked" : "live focus, chasing") + ")\n";
        out += "  bridge (sel):     " + bridgeLine(s_selBridgeArmed, s_selBridgeSourceGroup, s_selBridgeArmedAtMs) + "\n";
        out += "  bridge (primary): " + bridgeLine(s_priBridgeArmed, s_priBridgeSourceGroup, s_priBridgeArmedAtMs) + "\n";
        out += "  totals: " + std::to_string(totalBlocked) + " blocked, " + std::to_string(totalAllowed) + " allowed\n";
        out += "  per-hook:\n";
        out += "    data:  " + std::to_string(s_statsData.allowed.load()) + " allowed, " + std::to_string(s_statsData.blocked.load()) + " blocked\n";
        out += "    pri:   " + std::to_string(s_statsPri.allowed.load()) + " allowed, " + std::to_string(s_statsPri.blocked.load()) + " blocked\n";
        out += "    wlr:   " + std::to_string(s_statsWlr.allowed.load()) + " allowed, " + std::to_string(s_statsWlr.blocked.load()) + " blocked\n";
        out += "    ext:   " + std::to_string(s_statsExt.allowed.load()) + " allowed, " + std::to_string(s_statsExt.blocked.load()) + " blocked\n";
        out += "  client groups:\n";
        for (auto& [cl, grp] : s_clientGroup) {
            pid_t pid = getPid(cl);
            pid_t ppid = getPpid(pid);
            out += "    " + std::to_string((uintptr_t)cl) + " -> " + grp + " (pid " + std::to_string(pid) + ", ppid " + std::to_string(ppid) + ")\n";
        }
        out += "  pid map:\n";
        for (auto& [pid, grp] : s_pidGroup) {
            out += "    pid " + std::to_string(pid) + " -> " + grp + "\n";
        }
        out += "  recent events (newest first):\n";
        uint64_t idx = s_eventIdx.load();
        uint64_t count = std::min(idx, (uint64_t)s_eventLog.size());
        for (uint64_t i = 0; i < count; i++) {
            auto& e = s_eventLog[(idx - 1 - i) % s_eventLog.size()];
            out += "    " + e.ts + " [" + e.hook + "] " + e.srcGroup + " -> " + e.dstGroup
                 + " (pid " + std::to_string(e.dstPid) + ") "
                 + (e.allowed ? "ALLOWED" : "BLOCKED") + "\n";
        }
    } else {
        out = "{\"selectionSource\":\"" + jsonEscape(s_selSourceGroup) + "\","
              "\"primarySource\":\"" + jsonEscape(s_priSourceGroup) + "\","
              "\"selBridgeArmed\":" + (s_selBridgeArmed ? "true" : "false") + ","
              "\"selBridgeGroup\":\"" + jsonEscape(s_selBridgeSourceGroup) + "\","
              "\"priBridgeArmed\":" + (s_priBridgeArmed ? "true" : "false") + ","
              "\"priBridgeGroup\":\"" + jsonEscape(s_priBridgeSourceGroup) + "\","
              "\"blocked\":" + std::to_string(totalBlocked) + ","
              "\"allowed\":" + std::to_string(totalAllowed) + ","
              "\"events\":" + eventsToJson() + "}";
    }

    return out;
}

static std::string handleHyprctl(CgFormat fmt, std::string req) {
    CVarList vars(req, 0, ' ');
    if (vars.size() >= 2 && vars[1] == "bridge")
        return handleBridgeArm(fmt);
    return handleStatusDump(fmt);
}

APICALL EXPORT std::string PLUGIN_API_VERSION() {
    return HYPRLAND_API_VERSION;
}

APICALL EXPORT PLUGIN_DESCRIPTION_INFO PLUGIN_INIT(HANDLE handle) {
    s_handle = handle;

    const auto ver = HyprlandAPI::getHyprlandVersion(handle);
    HyprlandAPI::addNotification(handle, "[clip-guard] loaded for Hyprland " + ver.tag, CHyprColor{0.2, 0.8, 0.4, 1.0}, 3000);

    s_windowOpenListener  = Event::bus()->m_events.window.open.listen(onWindowOpen);
    s_windowOpenEarlyListener = Event::bus()->m_events.window.openEarly.listen(onWindowOpenEarly);
    s_windowTitleListener = Event::bus()->m_events.window.title.listen(onWindowTitle);
    s_windowCloseListener = Event::bus()->m_events.window.close.listen(onWindowClose);

    for (auto& w : CLIPGUARD_WINDOWS()) {
        if (!w)
            continue;
        auto* cl = clientFromWindow(w);
        if (cl)
            tagClient(cl, classifyWindow(w));
    }

    auto matches = HyprlandAPI::findFunctionsByName(handle, "sendSelectionToDevice");

    for (auto& m : matches) {
        if (m.demangled.contains("CWLDataDeviceProtocol")) {
            s_hookDataSend = HyprlandAPI::createFunctionHook(handle, m.address, (void*)hkSendSelectionToDevice);
            if (s_hookDataSend)
                s_hookDataSend->hook();
        }
        if (m.demangled.contains("CPrimarySelectionProtocol")) {
            s_hookPriSend = HyprlandAPI::createFunctionHook(handle, m.address, (void*)hkSendPrimarySelectionToDevice);
            if (s_hookPriSend)
                s_hookPriSend->hook();
        }
        if (m.demangled.contains("CDataDeviceWLRProtocol")) {
            s_hookWlrSend = HyprlandAPI::createFunctionHook(handle, m.address, (void*)hkSendWlrSelectionToDevice);
            if (s_hookWlrSend)
                s_hookWlrSend->hook();
        }
        if (m.demangled.contains("CExtDataDeviceProtocol")) {
            s_hookExtSend = HyprlandAPI::createFunctionHook(handle, m.address, (void*)hkSendExtSelectionToDevice);
            if (s_hookExtSend)
                s_hookExtSend->hook();
        }
    }

    auto initMatches = HyprlandAPI::findFunctionsByName(handle, "sendInitialSelections");
    for (auto& m : initMatches) {
        if (m.demangled.contains("CExtDataDevice")) {
            s_hookExtInit = HyprlandAPI::createFunctionHook(handle, m.address, (void*)hkExtSendInitialSelections);
            if (s_hookExtInit)
                s_hookExtInit->hook();
        }
        if (m.demangled.contains("CWLRDataDevice")) {
            s_hookWlrInit = HyprlandAPI::createFunctionHook(handle, m.address, (void*)hkWlrSendInitialSelections);
            if (s_hookWlrInit)
                s_hookWlrInit->hook();
        }
    }

    int hooked = 0;
    if (s_hookDataSend) hooked++;
    if (s_hookPriSend) hooked++;
    if (s_hookWlrSend) hooked++;
    if (s_hookExtSend) hooked++;
    if (s_hookExtInit) hooked++;
    if (s_hookWlrInit) hooked++;

    HyprlandAPI::addNotification(handle, "[clip-guard] hooked " + std::to_string(hooked) + "/6 clipboard methods", CHyprColor{0.2, 0.8, 0.4, 1.0}, 3000);

#ifdef CLIPGUARD_057
    HyprlandAPI::registerHyprCtlCommand(handle, IPC::Socket1::SCommand{
        .name    = "clipguard",
        .match   = IPC::Socket1::COMMAND_MATCH_PREFIX,
        .handler = [](const IPC::Socket1::SRequest& req) -> IPC::Socket1::SResponse { return handleHyprctl(req.format, req.command); },
    });
#else
    HyprlandAPI::registerHyprCtlCommand(handle, SHyprCtlCommand{
        .name  = "clipguard",
        .exact = false,
        .fn    = handleHyprctl,
    });
#endif

    return {"hypr-clip-guard", "VM clipboard isolation", "hydrix", "0.6.0"};
}

APICALL EXPORT void PLUGIN_EXIT() {
    if (s_hookDataSend)
        s_hookDataSend->unhook();
    if (s_hookPriSend)
        s_hookPriSend->unhook();
    if (s_hookWlrSend)
        s_hookWlrSend->unhook();
    if (s_hookExtSend)
        s_hookExtSend->unhook();
    if (s_hookExtInit)
        s_hookExtInit->unhook();
    if (s_hookWlrInit)
        s_hookWlrInit->unhook();

    s_windowOpenListener.reset();
    s_windowOpenEarlyListener.reset();
    s_windowTitleListener.reset();
    s_windowCloseListener.reset();

    for (auto& [cl, cc] : s_cleanupListeners) {
        wl_list_remove(&cc->listener.link);
        delete cc;
    }
    s_cleanupListeners.clear();

    s_clientGroup.clear();
    s_pidGroup.clear();
}
