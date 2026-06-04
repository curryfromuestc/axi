// -----------------------------------------------------------------------------
// fsdb_axi_check -- offline AXI protocol checker for the 4x4 axi_interconnect.
//
// Independent second source (separate from the in-sim scoreboard / SVA): it opens
// a Verdi FSDB with the FsdbReader_pure API, discovers the flattened AXI port
// vectors at the tb_axi_top scope, samples every port at each aclk rising edge,
// and re-checks four protocol properties:
//   (1) handshake stability  (VALID held + payload stable while VALID && !READY)
//   (2) burst completeness    (WLAST at AWLEN+1, RLAST at ARLEN+1)
//   (3) response pairing + DECERR mapping (no spurious B/R; resp matches addr map)
//   (4) no cross-id interleave inside a single master read burst
//
// Sampling note: the in-sim observers are `always @(posedge aclk)` blocks, which
// read pre-NBA values -- i.e. the values that were stable in the interval just
// before the edge. To reproduce exactly that snapshot from the waveform we sample
// at (T - offset), offset defaulting to 1 time unit before each rising edge. This
// captures negedge-driven stimulus and previous-posedge registered outputs, the
// same picture the scoreboard sees, and avoids the delta-cycle off-by-one that
// sampling exactly at T would introduce for registered outputs.
// -----------------------------------------------------------------------------
#ifdef NOVAS_FSDB
#undef NOVAS_FSDB
#endif

#include "ffrAPI.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <cstdint>
#include <string>
#include <vector>
#include <deque>
#include <unordered_map>

#ifndef FALSE
#define FALSE 0
#endif
#ifndef TRUE
#define TRUE 1
#endif

// ---------------- DUT geometry ----------------
static const int N_M   = 4;
static const int N_S   = 4;
static const int MID_W = 4;
static const int SID_W = 6;
static const int ADDR_W = 32;
static const int DATA_W = 128;
static const int STRB_W = 16;
static const int LEN_W  = 8;
static const unsigned RESP_OKAY   = 0x0;
static const unsigned RESP_DECERR = 0x3;

// ---------------- per-signal static info ----------------
struct SigInfo {
    fsdbVarIdcode idcode;
    int           bitsize;   // total flattened width
    int           lbitnum;
    int           rbitnum;
    int           fw;        // per-port field width
    int           nports;    // N_M or N_S (1 for clk/reset)
    bool          found;
};

// One value change of a signal: time + normalized LSB-first bit chars.
struct VC {
    uint64_t          t;
    std::vector<char> bits; // LSB-first ('0'/'1'/'x'/'z'/'u')
};
// Full value-change timeline of one signal (sorted ascending by time).
typedef std::vector<VC> Timeline;

// A per-cycle snapshot: for each wanted signal, a pointer to the in-effect bit
// vector (the last change at-or-before the sample time), or NULL if undefined.
struct Sample {
    uint64_t                            t;
    std::vector<const std::vector<char>*> v; // [sigIndex] -> bits or NULL
};

// ---------------- tree-traversal state ----------------
struct WantDef { const char *name; int fw; int nports; };

// Master + slave + clock/reset signals we need. fw = per-port width.
static const WantDef WANTED[] = {
    {"aclk",      1,        1},
    {"aresetn",   1,        1},
    // master input channels (TB -> DUT)
    {"m_awid",    MID_W,    N_M}, {"m_awaddr", ADDR_W, N_M}, {"m_awlen", LEN_W, N_M},
    {"m_awsize",  3,        N_M}, {"m_awburst", 2,     N_M}, {"m_awvalid", 1, N_M},
    {"m_awready", 1,        N_M},
    {"m_wdata",   DATA_W,   N_M}, {"m_wstrb", STRB_W,  N_M}, {"m_wlast", 1, N_M},
    {"m_wvalid",  1,        N_M}, {"m_wready", 1,       N_M},
    {"m_bid",     MID_W,    N_M}, {"m_bresp", 2,        N_M}, {"m_bvalid", 1, N_M},
    {"m_bready",  1,        N_M},
    {"m_arid",    MID_W,    N_M}, {"m_araddr", ADDR_W, N_M}, {"m_arlen", LEN_W, N_M},
    {"m_arsize",  3,        N_M}, {"m_arburst", 2,     N_M}, {"m_arvalid", 1, N_M},
    {"m_arready", 1,        N_M},
    {"m_rid",     MID_W,    N_M}, {"m_rdata", DATA_W,  N_M}, {"m_rresp", 2, N_M},
    {"m_rlast",   1,        N_M}, {"m_rvalid", 1,       N_M}, {"m_rready", 1, N_M},
    // slave channels (DUT <-> slave models) -- used for handshake stability only
    {"s_awid",    SID_W,    N_S}, {"s_awaddr", ADDR_W, N_S}, {"s_awlen", LEN_W, N_S},
    {"s_awsize",  3,        N_S}, {"s_awburst", 2,     N_S}, {"s_awvalid", 1, N_S},
    {"s_awready", 1,        N_S},
    {"s_wdata",   DATA_W,   N_S}, {"s_wstrb", STRB_W,  N_S}, {"s_wlast", 1, N_S},
    {"s_wvalid",  1,        N_S}, {"s_wready", 1,       N_S},
    {"s_bid",     SID_W,    N_S}, {"s_bresp", 2,        N_S}, {"s_bvalid", 1, N_S},
    {"s_bready",  1,        N_S},
    {"s_arid",    SID_W,    N_S}, {"s_araddr", ADDR_W, N_S}, {"s_arlen", LEN_W, N_S},
    {"s_arsize",  3,        N_S}, {"s_arburst", 2,     N_S}, {"s_arvalid", 1, N_S},
    {"s_arready", 1,        N_S},
    {"s_rid",     SID_W,    N_S}, {"s_rdata", DATA_W,  N_S}, {"s_rresp", 2, N_S},
    {"s_rlast",   1,        N_S}, {"s_rvalid", 1,       N_S}, {"s_rready", 1, N_S},
};
static const int NWANT = (int)(sizeof(WANTED) / sizeof(WANTED[0]));

static std::unordered_map<std::string, int> g_wantIndex;   // name -> index in WANTED
static SigInfo                              g_sig[NWANT];   // resolved per wanted signal
#define IX(nm) g_wantIndex[nm]                              // wanted-signal index by name

// scope stack maintained during tree traversal
static std::vector<std::string> g_scope;

static bool_T MyTreeCB(fsdbTreeCBType cb_type, void * /*client*/, void *cb_data)
{
    switch (cb_type) {
    case FSDB_TREE_CBT_SCOPE: {
        fsdbTreeCBDataScope *s = (fsdbTreeCBDataScope *)cb_data;
        g_scope.push_back(s->name ? s->name : "");
        break;
    }
    case FSDB_TREE_CBT_UPSCOPE:
        if (!g_scope.empty()) g_scope.pop_back();
        break;
    case FSDB_TREE_CBT_VAR: {
        fsdbTreeCBDataVar *v = (fsdbTreeCBDataVar *)cb_data;
        // Only top-level ports of scope tb_axi_top. FSDB reports vector vars with
        // a "[msb:lsb]" suffix on the leaf name (e.g. "m_awvalid[3:0]"); scalars
        // have none. Strip the suffix before matching.
        if (!g_scope.empty() && g_scope.back() == "tb_axi_top" && v->name) {
            const char *p = v->name;
            const char *lb = strchr(p, '[');
            std::string base = lb ? std::string(p, (size_t)(lb - p)) : std::string(p);
            std::unordered_map<std::string, int>::iterator it = g_wantIndex.find(base);
            if (it != g_wantIndex.end()) {
                SigInfo &si = g_sig[it->second];
                if (!si.found) {           // first (and only) hit at top scope
                    si.idcode  = v->u.idcode;
                    si.lbitnum = v->lbitnum;
                    si.rbitnum = v->rbitnum;
                    int w = v->lbitnum - v->rbitnum;
                    si.bitsize = (w >= 0 ? w : -w) + 1;
                    si.found   = true;
                }
            }
        }
        break;
    }
    default:
        break;
    }
    return TRUE;
}

// ---------------- value decode helpers ----------------
static inline char bitChar(byte_T b)
{
    switch (b) {
    case FSDB_BT_VCD_0: return '0';
    case FSDB_BT_VCD_1: return '1';
    case FSDB_BT_VCD_X: return 'x';
    case FSDB_BT_VCD_Z: return 'z';
    default:            return 'u';
    }
}

// Decode the currently-positioned handle's value into LSB-first chars.
// vc[0] is the MSB; returns false if no usable value.
static bool decodeVC(ffrVCTrvsHdl h, int bitsize, std::vector<char> &dst)
{
    dst.assign(bitsize, 'u');
    if (h->ffrGetBytesPerBit() != FSDB_BYTES_PER_BIT_1B) return false;
    byte_T *vc = NULL;
    if (FSDB_RC_SUCCESS != h->ffrGetVC(&vc) || vc == NULL) return false;
    uint_T n = h->ffrGetBitSize();
    for (uint_T i = 0; i < n && (int)i < bitsize; i++)
        dst[n - 1 - i] = bitChar(vc[i]); // LSB-first offset = (n-1 - i)
    return true;
}

// Value of signal `sidx` in effect at sample time: last change at-or-before t.
// Returns NULL when undefined (no change yet / signal absent).
static const std::vector<char> *lookup(const Timeline &tl, uint64_t t)
{
    // largest index with tl[idx].t <= t (binary search)
    int lo = 0, hi = (int)tl.size() - 1, ans = -1;
    while (lo <= hi) {
        int mid = (lo + hi) >> 1;
        if (tl[mid].t <= t) { ans = mid; lo = mid + 1; }
        else hi = mid - 1;
    }
    return (ans < 0) ? NULL : &tl[ans].bits;
}

// LSB-first bit at offset (returns 0/1/-1 unknown)
static inline int sbit(const Sample &s, int sidx, int off)
{
    const std::vector<char> *p = s.v[sidx];
    if (!p || off < 0 || off >= (int)p->size()) return -1;
    char c = (*p)[off];
    if (c == '1') return 1;
    if (c == '0') return 0;
    return -1; // x / z / u -> unknown
}

// one-bit-per-port signal: value for port p (returns 0/1/-1)
static inline int portBit(const Sample &s, int sidx, int port)
{
    return sbit(s, sidx, port); // fw==1 -> offset == port
}

// extract an unsigned field for port p (fw <= 32); known=false if any x/z
static unsigned fieldU(const Sample &s, int sidx, int port, int fw, bool &known)
{
    unsigned val = 0;
    known = true;
    int base = port * fw;
    for (int b = 0; b < fw; b++) {
        int bit = sbit(s, sidx, base + b);
        if (bit < 0) { known = false; }
        else if (bit) val |= (1u << b);
    }
    return val;
}

// compare a per-port payload slice between two samples (true == identical chars)
static bool sliceEq(const Sample &a, const Sample &b, int sidx, int port, int fw)
{
    const std::vector<char> *pa = a.v[sidx];
    const std::vector<char> *pb = b.v[sidx];
    if (!pa || !pb) return false;
    int base = port * fw;
    for (int i = 0; i < fw; i++) {
        int off = base + i;
        if (off >= (int)pa->size() || off >= (int)pb->size()) return false;
        if ((*pa)[off] != (*pb)[off]) return false;
    }
    return true;
}

// ---------------- outstanding-transaction tracking ----------------
struct WCmd { unsigned len; bool mapped; unsigned beat; };
struct BCmd { unsigned id;  bool mapped; };
struct RCmd { unsigned len; bool mapped; unsigned beat; };

// ---------------- 64-bit time helpers ----------------
static inline uint64_t tag2u(const fsdbTag64 &t) { return ((uint64_t)t.H << 32) | (uint64_t)t.L; }

// ---------------- check engine ----------------
struct Result {
    uint64_t c_aw, c_w, c_b, c_ar, c_r, c_hs, c_cycles;
    uint64_t v_total, v_hs, v_burst, v_pair, v_intlv;
    Result() : c_aw(0), c_w(0), c_b(0), c_ar(0), c_r(0), c_hs(0), c_cycles(0),
               v_total(0), v_hs(0), v_burst(0), v_pair(0), v_intlv(0) {}
};

// Run all four protocol checks over the in-memory timelines, sampling each
// aclk rising edge at (edge - offset). Used for the real FSDB and the selftest.
static void runChecks(const std::vector<Timeline> &TL,
                      const std::vector<uint64_t> &edges,
                      uint64_t offset, int print_cap, bool verbose, Result &R)
{
    (void)verbose;
    const int I_arst = IX("aresetn");
    const int I_awv  = IX("m_awvalid"), I_awr = IX("m_awready"), I_awa = IX("m_awaddr"), I_awl = IX("m_awlen"), I_awid = IX("m_awid"), I_aws = IX("m_awsize"), I_awb = IX("m_awburst");
    const int I_wv   = IX("m_wvalid"),  I_wr  = IX("m_wready"),  I_wl  = IX("m_wlast"),  I_wd = IX("m_wdata"), I_ws = IX("m_wstrb");
    const int I_bv   = IX("m_bvalid"),  I_br  = IX("m_bready"),  I_bid = IX("m_bid"),    I_brs = IX("m_bresp");
    const int I_arv  = IX("m_arvalid"), I_arr = IX("m_arready"), I_ara = IX("m_araddr"), I_arl = IX("m_arlen"), I_arid = IX("m_arid"), I_ars = IX("m_arsize"), I_arb = IX("m_arburst");
    const int I_rv   = IX("m_rvalid"),  I_rr  = IX("m_rready"),  I_rl  = IX("m_rlast"),  I_rid = IX("m_rid"),  I_rrs = IX("m_rresp"), I_rd = IX("m_rdata");

    std::deque<WCmd> w_track[N_M];      // awaiting W beats, AW order
    std::deque<BCmd> b_expect[N_M];     // awaiting B, AW order
    std::deque<RCmd> rd_track[N_M][16]; // awaiting R, per ARID, AR order
    bool     r_in_burst[N_M];
    unsigned r_burst_id[N_M];
    for (int m = 0; m < N_M; m++) { r_in_burst[m] = false; r_burst_id[m] = 0; }
    int printed = 0;

#define REPORT(cat, fmt, ...)                                              \
    do {                                                                   \
        R.v_total++; R.cat++;                                              \
        if (printed < print_cap) {                                         \
            printf("  VIOLATION " fmt "\n", __VA_ARGS__); printed++;       \
            if (printed == print_cap) printf("  ... (further violations suppressed)\n"); \
        }                                                                  \
    } while (0)

    struct Chan { const char *tag; int vIdx, rIdx, nports; int pay[6]; int payN; };
    Chan chans[] = {
        {"m_AW", I_awv, I_awr, N_M, {I_awid, I_awa, I_awl, I_aws, I_awb, -1}, 5},
        {"m_W",  I_wv,  I_wr,  N_M, {I_wd,  I_ws,  I_wl,  -1, -1, -1}, 3},
        {"m_AR", I_arv, I_arr, N_M, {I_arid, I_ara, I_arl, I_ars, I_arb, -1}, 5},
        {"m_B",  I_bv,  I_br,  N_M, {I_bid, I_brs, -1, -1, -1, -1}, 2},
        {"m_R",  I_rv,  I_rr,  N_M, {I_rid, I_rrs, I_rd, I_rl, -1, -1}, 4},
        {"s_AW", IX("s_awvalid"), IX("s_awready"), N_S, {IX("s_awid"), IX("s_awaddr"), IX("s_awlen"), IX("s_awsize"), IX("s_awburst"), -1}, 5},
        {"s_W",  IX("s_wvalid"),  IX("s_wready"),  N_S, {IX("s_wdata"), IX("s_wstrb"), IX("s_wlast"), -1, -1, -1}, 3},
        {"s_AR", IX("s_arvalid"), IX("s_arready"), N_S, {IX("s_arid"), IX("s_araddr"), IX("s_arlen"), IX("s_arsize"), IX("s_arburst"), -1}, 5},
        {"s_B",  IX("s_bvalid"),  IX("s_bready"),  N_S, {IX("s_bid"), IX("s_bresp"), -1, -1, -1, -1}, 2},
        {"s_R",  IX("s_rvalid"),  IX("s_rready"),  N_S, {IX("s_rid"), IX("s_rdata"), IX("s_rresp"), IX("s_rlast"), -1, -1}, 4},
    };
    const int NCHAN = (int)(sizeof(chans) / sizeof(chans[0]));

    Sample prev, cur;
    prev.v.resize(NWANT);
    cur.v.resize(NWANT);
    bool have_prev = false;
    int  prev_e = -2;

    for (int e = 0; e < (int)edges.size(); e++) {
        uint64_t T = edges[e];
        uint64_t st = (T >= offset) ? (T - offset) : 0; // sample time

        cur.t = st;
        for (int i = 0; i < NWANT; i++)
            cur.v[i] = lookup(TL[i], st);

        int rst = portBit(cur, I_arst, 0);
        if (rst != 1) { have_prev = false; prev_e = e; continue; }  // skip reset cycles
        R.c_cycles++;

        bool adjacent = have_prev && (prev_e == e - 1);

        // ---- check 1: handshake stability (prev cycle had VALID && !READY) ----
        if (adjacent) {
            for (int ch = 0; ch < NCHAN; ch++) {
                const Chan &C = chans[ch];
                for (int p = 0; p < C.nports; p++) {
                    if (portBit(prev, C.vIdx, p) == 1 && portBit(prev, C.rIdx, p) == 0) {
                        R.c_hs++;
                        if (portBit(cur, C.vIdx, p) != 1) {
                            REPORT(v_hs, "[handshake] t=%llu %s[%d] VALID dropped while waiting for READY",
                                   (unsigned long long)cur.t, C.tag, p);
                            continue;
                        }
                        bool stable = true;
                        for (int k = 0; k < C.payN; k++)
                            if (!sliceEq(prev, cur, C.pay[k], p, g_sig[C.pay[k]].fw)) { stable = false; break; }
                        if (!stable)
                            REPORT(v_hs, "[handshake] t=%llu %s[%d] payload changed while VALID && !READY",
                                   (unsigned long long)cur.t, C.tag, p);
                    }
                }
            }
        }

        // ---- accept-event checks (per master) on this cycle ----
        for (int m = 0; m < N_M; m++) {
            bool kn;
            // AW accept -> record write burst + B expectation
            if (portBit(cur, I_awv, m) == 1 && portBit(cur, I_awr, m) == 1) {
                unsigned len  = fieldU(cur, I_awl, m, LEN_W, kn);
                unsigned addr = fieldU(cur, I_awa, m, ADDR_W, kn);
                bool mapped   = ((addr >> 24) <= 3u);
                WCmd wc; wc.len = len; wc.mapped = mapped; wc.beat = 0;
                w_track[m].push_back(wc);
                BCmd bc; bc.id = fieldU(cur, I_awid, m, MID_W, kn); bc.mapped = mapped;
                b_expect[m].push_back(bc);
                R.c_aw++;
            }
            // W beat -> burst completeness (WLAST at AWLEN+1, AW order)
            if (portBit(cur, I_wv, m) == 1 && portBit(cur, I_wr, m) == 1) {
                int wlast = portBit(cur, I_wl, m);
                if (w_track[m].empty()) {
                    REPORT(v_burst, "[burst] t=%llu m_W[%d] W beat with no outstanding AW",
                           (unsigned long long)cur.t, m);
                } else {
                    WCmd &h = w_track[m].front();
                    bool want_last = (h.beat == h.len);
                    if ((wlast == 1) != want_last)
                        REPORT(v_burst, "[burst] t=%llu m_W[%d] WLAST=%d at beat %u of len %u (expect last on beat %u)",
                               (unsigned long long)cur.t, m, wlast, h.beat, h.len, h.len);
                    if (wlast == 1) w_track[m].pop_front();
                    else            h.beat++;
                }
                R.c_w++;
            }
            // B response -> pairing + DECERR mapping (AW order)
            if (portBit(cur, I_bv, m) == 1 && portBit(cur, I_br, m) == 1) {
                unsigned resp = fieldU(cur, I_brs, m, 2, kn);
                if (b_expect[m].empty()) {
                    REPORT(v_pair, "[pairing] t=%llu m_B[%d] spurious B (no outstanding write)",
                           (unsigned long long)cur.t, m);
                } else {
                    BCmd bc = b_expect[m].front(); b_expect[m].pop_front();
                    unsigned exp = bc.mapped ? RESP_OKAY : RESP_DECERR;
                    if (!kn || resp != exp)
                        REPORT(v_pair, "[pairing] t=%llu m_B[%d] BRESP=0x%x expect 0x%x (%s addr)",
                               (unsigned long long)cur.t, m, resp, exp, bc.mapped ? "mapped" : "unmapped");
                }
                R.c_b++;
            }
            // AR accept -> record read burst per id
            if (portBit(cur, I_arv, m) == 1 && portBit(cur, I_arr, m) == 1) {
                unsigned len  = fieldU(cur, I_arl, m, LEN_W, kn);
                unsigned addr = fieldU(cur, I_ara, m, ADDR_W, kn);
                unsigned id   = fieldU(cur, I_arid, m, MID_W, kn) & 0xf;
                bool mapped   = ((addr >> 24) <= 3u);
                RCmd rc; rc.len = len; rc.mapped = mapped; rc.beat = 0;
                rd_track[m][id].push_back(rc);
                R.c_ar++;
            }
            // R beat -> burst completeness + pairing/DECERR + no-interleave
            if (portBit(cur, I_rv, m) == 1 && portBit(cur, I_rr, m) == 1) {
                unsigned id   = fieldU(cur, I_rid, m, MID_W, kn) & 0xf;
                int      rlast = portBit(cur, I_rl, m);
                unsigned resp = fieldU(cur, I_rrs, m, 2, kn);

                // check 4: RID must stay constant within a burst (up to RLAST)
                if (!r_in_burst[m]) { r_in_burst[m] = true; r_burst_id[m] = id; }
                else if (id != r_burst_id[m])
                    REPORT(v_intlv, "[interleave] t=%llu m_R[%d] RID changed mid-burst %u -> %u",
                           (unsigned long long)cur.t, m, r_burst_id[m], id);

                if (rd_track[m][id].empty()) {
                    REPORT(v_pair, "[pairing] t=%llu m_R[%d] spurious R id=%u (no outstanding read)",
                           (unsigned long long)cur.t, m, id);
                } else {
                    RCmd &h = rd_track[m][id].front();
                    bool want_last = (h.beat == h.len);
                    if ((rlast == 1) != want_last)
                        REPORT(v_burst, "[burst] t=%llu m_R[%d] RLAST=%d at beat %u of len %u (expect last on beat %u)",
                               (unsigned long long)cur.t, m, rlast, h.beat, h.len, h.len);
                    unsigned exp = h.mapped ? RESP_OKAY : RESP_DECERR;
                    if (!kn || resp != exp)
                        REPORT(v_pair, "[pairing] t=%llu m_R[%d] RRESP=0x%x expect 0x%x (%s addr)",
                               (unsigned long long)cur.t, m, resp, exp, h.mapped ? "mapped" : "unmapped");
                    if (rlast == 1) rd_track[m][id].pop_front();
                    else            h.beat++;
                }
                if (rlast == 1) r_in_burst[m] = false; // burst closed
                R.c_r++;
            }
        }

        std::swap(prev.v, cur.v);
        prev.t = cur.t;
        have_prev = true;
        prev_e = e;
    }
#undef REPORT
}

// ---------------- self-test (sensitivity proof) ----------------
// Populate signal geometry without opening any FSDB.
static void initGeometryNoFile()
{
    for (int i = 0; i < NWANT; i++) {
        g_wantIndex[WANTED[i].name] = i;
        g_sig[i].fw     = WANTED[i].fw;
        g_sig[i].nports = WANTED[i].nports;
        g_sig[i].bitsize = WANTED[i].fw * WANTED[i].nports;
        g_sig[i].lbitnum = g_sig[i].bitsize - 1;
        g_sig[i].rbitnum = 0;
        g_sig[i].found  = true;
    }
}

// Set one port-field of a signal to `val` at time t (carrying prior bits).
static void sp(std::vector<Timeline> &TL, const char *name, uint64_t t, int port, unsigned val)
{
    int s = IX(name), fw = g_sig[s].fw, bs = g_sig[s].bitsize;
    std::vector<char> bits;
    if (!TL[s].empty()) bits = TL[s].back().bits;   // carry forward
    else                bits.assign(bs, '0');
    for (int b = 0; b < fw; b++) bits[port * fw + b] = ((val >> b) & 1u) ? '1' : '0';
    if (!TL[s].empty() && TL[s].back().t == t) TL[s].back().bits = bits;
    else { VC v; v.t = t; v.bits = bits; TL[s].push_back(v); }
}

// Each scenario injects exactly one defect; we assert the matching check fires.
// Sampling offset is 0 here so the sample time equals the (synthetic) edge time.
static int selfTest()
{
    initGeometryNoFile();
    int fails = 0;
    printf("FSDB_CHECK: SELFTEST (sensitivity of the four checks)\n");

    // --- A: handshake stability -- payload changes while VALID && !READY ---
    {
        std::vector<Timeline> TL(NWANT);
        std::vector<uint64_t> edges = {10, 20};
        sp(TL, "aresetn", 0, 0, 1);
        sp(TL, "m_awvalid", 0, 0, 1);   // master0 AW VALID held
        sp(TL, "m_awready", 0, 0, 0);   // never READY -> stalled
        sp(TL, "m_awaddr",  0, 0, 0x100);
        sp(TL, "m_awaddr", 15, 0, 0x200); // payload mutates during the stall -> illegal
        Result R; runChecks(TL, edges, 0, 20, false, R);
        bool ok = R.v_hs > 0;
        printf("  A handshake : v_hs=%llu -> %s\n", (unsigned long long)R.v_hs, ok ? "FIRED" : "MISSED");
        if (!ok) fails++;
    }
    // --- B: burst completeness -- RLAST asserted on the wrong beat ---
    {
        std::vector<Timeline> TL(NWANT);
        std::vector<uint64_t> edges = {10, 20};
        sp(TL, "aresetn", 0, 0, 1);
        sp(TL, "m_arvalid", 10, 0, 1); sp(TL, "m_arready", 10, 0, 1);
        sp(TL, "m_arlen", 10, 0, 2);   // len=2 -> RLAST must be on beat 2
        sp(TL, "m_araddr", 10, 0, 0);  // mapped
        sp(TL, "m_arvalid", 15, 0, 0); sp(TL, "m_arready", 15, 0, 0);
        sp(TL, "m_rvalid", 20, 0, 1); sp(TL, "m_rready", 20, 0, 1);
        sp(TL, "m_rid", 20, 0, 0); sp(TL, "m_rresp", 20, 0, RESP_OKAY);
        sp(TL, "m_rlast", 20, 0, 1);   // RLAST on beat 0 of a len-2 burst -> illegal
        Result R; runChecks(TL, edges, 0, 20, false, R);
        bool ok = R.v_burst > 0;
        printf("  B burst     : v_burst=%llu -> %s\n", (unsigned long long)R.v_burst, ok ? "FIRED" : "MISSED");
        if (!ok) fails++;
    }
    // --- C: response pairing -- mapped read returns DECERR instead of OKAY ---
    {
        std::vector<Timeline> TL(NWANT);
        std::vector<uint64_t> edges = {10, 20};
        sp(TL, "aresetn", 0, 0, 1);
        sp(TL, "m_arvalid", 10, 0, 1); sp(TL, "m_arready", 10, 0, 1);
        sp(TL, "m_arlen", 10, 0, 0); sp(TL, "m_araddr", 10, 0, 0); // mapped, 1 beat
        sp(TL, "m_arvalid", 15, 0, 0); sp(TL, "m_arready", 15, 0, 0);
        sp(TL, "m_rvalid", 20, 0, 1); sp(TL, "m_rready", 20, 0, 1);
        sp(TL, "m_rid", 20, 0, 0); sp(TL, "m_rlast", 20, 0, 1);
        sp(TL, "m_rresp", 20, 0, RESP_DECERR); // mapped addr must be OKAY -> illegal
        Result R; runChecks(TL, edges, 0, 20, false, R);
        bool ok = R.v_pair > 0;
        printf("  C pairing   : v_pair=%llu -> %s\n", (unsigned long long)R.v_pair, ok ? "FIRED" : "MISSED");
        if (!ok) fails++;
    }
    // --- D: no cross-id interleave -- RID switches mid-burst ---
    {
        std::vector<Timeline> TL(NWANT);
        std::vector<uint64_t> edges = {10, 15, 20, 30};
        sp(TL, "aresetn", 0, 0, 1);
        // accept read id0 (len1 -> 2 beats) then id1 (len0 -> 1 beat)
        sp(TL, "m_arvalid", 10, 0, 1); sp(TL, "m_arready", 10, 0, 1);
        sp(TL, "m_arid", 10, 0, 0); sp(TL, "m_arlen", 10, 0, 1); sp(TL, "m_araddr", 10, 0, 0);
        sp(TL, "m_arid", 15, 0, 1); sp(TL, "m_arlen", 15, 0, 0); // second AR, id1, len0
        sp(TL, "m_arvalid", 20, 0, 0); sp(TL, "m_arready", 20, 0, 0);
        // R: beat0 of id0 burst (rlast=0), then a beat with id1 before id0 finished
        sp(TL, "m_rvalid", 20, 0, 1); sp(TL, "m_rready", 20, 0, 1);
        sp(TL, "m_rid", 20, 0, 0); sp(TL, "m_rlast", 20, 0, 0); sp(TL, "m_rresp", 20, 0, RESP_OKAY);
        sp(TL, "m_rid", 30, 0, 1); sp(TL, "m_rlast", 30, 0, 1);  // RID jumps mid id0 burst -> illegal
        Result R; runChecks(TL, edges, 0, 20, false, R);
        bool ok = R.v_intlv > 0;
        printf("  D interleave: v_intlv=%llu -> %s\n", (unsigned long long)R.v_intlv, ok ? "FIRED" : "MISSED");
        if (!ok) fails++;
    }

    if (fails == 0) { printf("FSDB_CHECK: SELFTEST PASS (all 4 checks fire on crafted defects)\n"); return 0; }
    printf("FSDB_CHECK: SELFTEST FAIL (%d check(s) did not fire)\n", fails);
    return 1;
}

int main(int argc, char *argv[])
{
    const char *fsdb_path = NULL;
    uint64_t    offset    = 1;     // time units sampled before each rising edge
    bool        verbose   = false;
    bool        selftest  = false;
    int         print_cap = 60;    // cap printed violations (still counted)

    for (int i = 1; i < argc; i++) {
        if (!strcmp(argv[i], "--offset") && i + 1 < argc) offset = strtoull(argv[++i], NULL, 0);
        else if (!strcmp(argv[i], "--verbose")) verbose = true;
        else if (!strcmp(argv[i], "--selftest")) selftest = true;
        else if (!strcmp(argv[i], "--cap") && i + 1 < argc) print_cap = atoi(argv[++i]);
        else if (argv[i][0] != '-') fsdb_path = argv[i];
    }
    if (selftest) return selfTest();
    if (!fsdb_path) {
        fprintf(stderr, "usage: %s <fsdb> [--offset N] [--verbose] [--cap N] | --selftest\n", argv[0]);
        return 2;
    }

    if (FALSE == ffrObject::ffrIsFSDB(fsdb_path)) {
        fprintf(stderr, "FSDB_CHECK: ERROR %s is not an fsdb file.\n", fsdb_path);
        return 2;
    }
    ffrFSDBInfo info;
    ffrObject::ffrGetFSDBInfo(fsdb_path, info);
    if (FSDB_FT_VERILOG != info.file_type) {
        fprintf(stderr, "FSDB_CHECK: ERROR %s is not a verilog-type fsdb.\n", fsdb_path);
        return 2;
    }

    // index wanted signals
    for (int i = 0; i < NWANT; i++) {
        g_wantIndex[WANTED[i].name] = i;
        g_sig[i].found = false;
        g_sig[i].fw    = WANTED[i].fw;
        g_sig[i].nports = WANTED[i].nports;
    }

    ffrObject *obj = ffrObject::ffrOpen3((str_T)fsdb_path);
    if (NULL == obj) {
        fprintf(stderr, "FSDB_CHECK: ERROR ffrOpen3 failed.\n");
        return 2;
    }
    obj->ffrSetTreeCBFunc(MyTreeCB, NULL);
    if (FSDB_FT_VERILOG != obj->ffrGetFileType()) {
        fprintf(stderr, "FSDB_CHECK: ERROR file type is not verilog.\n");
        obj->ffrClose();
        return 2;
    }
    obj->ffrReadScopeVarTree();

    // verify all wanted signals were discovered
    int missing = 0;
    for (int i = 0; i < NWANT; i++) {
        if (!g_sig[i].found) { fprintf(stderr, "FSDB_CHECK: ERROR signal not found: tb_axi_top.%s\n", WANTED[i].name); missing++; }
    }
    if (missing) { obj->ffrClose(); return 2; }

    // Load value changes for every wanted signal, then extract each signal's full
    // value-change timeline into memory. We build timelines one handle at a time
    // (create -> walk -> free): this Verdi reader corrupts ffrGotoXTag/ffrGetVC
    // when many traverse handles are held live simultaneously, so we never keep
    // more than one handle alive. Sampling then reads from memory (also faster).
    for (int i = 0; i < NWANT; i++) obj->ffrAddToSignalList(g_sig[i].idcode);
    obj->ffrLoadSignals();
    std::vector<Timeline> TL(NWANT);
    for (int i = 0; i < NWANT; i++) {
        ffrVCTrvsHdl h = obj->ffrCreateVCTraverseHandle(g_sig[i].idcode);
        if (NULL == h) {
            fprintf(stderr, "FSDB_CHECK: ERROR traverse handle failed for %s\n", WANTED[i].name);
            obj->ffrClose();
            return 2;
        }
        if (TRUE == h->ffrHasIncoreVC()) {
            fsdbTag64 t;
            h->ffrGetMinXTag((void *)&t);
            h->ffrGotoXTag((void *)&t);
            do {
                h->ffrGetXTag(&t);
                VC vc;
                vc.t = tag2u(t);
                decodeVC(h, g_sig[i].bitsize, vc.bits);
                TL[i].push_back(vc);
            } while (FSDB_RC_SUCCESS == h->ffrGotoNextVC());
        }
        h->ffrFree();
    }

    // ---- spike proof: print discovered AXI signals + idcode + width ----
    printf("FSDB_CHECK: opened %s (verilog)\n", fsdb_path);
    printf("FSDB_CHECK: discovered %d top-level AXI signals at scope tb_axi_top:\n", NWANT);
    for (int i = 0; i < NWANT; i++) {
        const SigInfo &si = g_sig[i];
        printf("  tb_axi_top.%-10s [%d:%d] width=%-3d ports=%-2d fw=%-3d idcode=%llu\n",
               WANTED[i].name, si.lbitnum, si.rbitnum, si.bitsize, si.nports, si.fw,
               (unsigned long long)si.idcode);
    }
    fflush(stdout);

    const int I_aclk = IX("aclk");

    // ---- collect aclk rising-edge times from its timeline (0 -> 1) ----
    std::vector<uint64_t> edges;
    {
        const Timeline &clk = TL[I_aclk];
        int prev = -1;
        for (size_t k = 0; k < clk.size(); k++) {
            char c0 = clk[k].bits.empty() ? 'u' : clk[k].bits[0];
            int cur = (c0 == '1') ? 1 : (c0 == '0' ? 0 : -1);
            if (prev == 0 && cur == 1) edges.push_back(clk[k].t);
            prev = cur;
        }
        if (edges.empty()) { fprintf(stderr, "FSDB_CHECK: ERROR no aclk rising edges.\n"); obj->ffrClose(); return 2; }
    }
    printf("FSDB_CHECK: aclk rising edges = %zu, sampling at edge-%llu time units\n",
           edges.size(), (unsigned long long)offset);
    fflush(stdout);

    // ---- run the four checks over the in-memory timelines ----
    Result R;
    runChecks(TL, edges, offset, print_cap, verbose, R);

    // close (per-signal handles were already freed during timeline extraction)
    obj->ffrClose();

    // ---- summary ----
    printf("FSDB_CHECK: cycles(post-reset)=%llu  AW=%llu W=%llu B=%llu AR=%llu R=%llu  handshake-stall-checks=%llu\n",
           (unsigned long long)R.c_cycles, (unsigned long long)R.c_aw, (unsigned long long)R.c_w,
           (unsigned long long)R.c_b, (unsigned long long)R.c_ar, (unsigned long long)R.c_r,
           (unsigned long long)R.c_hs);
    printf("FSDB_CHECK: handshake=%s burst=%s pairing=%s interleave=%s, beats checked=%llu\n",
           R.v_hs ? "FAIL" : "ok", R.v_burst ? "FAIL" : "ok", R.v_pair ? "FAIL" : "ok",
           R.v_intlv ? "FAIL" : "ok",
           (unsigned long long)(R.c_w + R.c_r + R.c_b));
    if (verbose || R.v_total)
        printf("FSDB_CHECK: violations by check: handshake=%llu burst=%llu pairing=%llu interleave=%llu\n",
               (unsigned long long)R.v_hs, (unsigned long long)R.v_burst,
               (unsigned long long)R.v_pair, (unsigned long long)R.v_intlv);

    if (R.v_total == 0) {
        printf("FSDB_CHECK: PASS violations=0\n");
        return 0;
    }
    printf("FSDB_CHECK: FAIL violations=%llu\n", (unsigned long long)R.v_total);
    return 1;
}
