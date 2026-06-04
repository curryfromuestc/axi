# Project lint waivers with written rationale (SpyGlass lint/lint_rtl).
# Each waived rule is a benign, intentional design pattern; see the comment.

# One-hot grant -> binary index decode (axi_mst_rd/axi_mst_wr/axi_slv_rd/axi_slv_wr):
#   range-select of the bounded loop index is intentional and width-safe.
waive -rule {W216} \
    -comment "One-hot grant to binary index decode: bounded loop-index range-select is intentional and width-safe."

#   the grant vector is one-hot, so at most one loop iteration assigns the index.
waive -rule {W415a} \
    -comment "One-hot grant index decode: grant is one-hot, so at most one loop iteration assigns the index (single effective assignment)."

# FIFO / queue storage arrays (WSRC FIFO, error-slave AR/AW queues) are intentionally
# not reset; head/tail/count pointers ARE reset, so every entry is written before read.
waive -rule {STARC05-1.3.1.3} \
    -comment "FIFO/queue storage RAM is intentionally unreset; head/tail/count are reset so entries are always written before they are read."

# axi_err_slave exposes the full AXI slave interface for uniform crossbar wiring;
# address/size/burst/data are aggregated into an unused sink (only id/len are needed
# to generate DECERR responses).
waive -du {axi_err_slave} -rule {W528} \
    -comment "err slave presents the full slave interface for uniform wiring; address/size/burst/data are unused as only id/len are needed for DECERR."

# Arbiter grant_valid is unused at the master R/B muxes (m_rvalid/m_bvalid derive
# from the one-hot grant directly); the output is intentionally left open.
waive -du {axi_mst_rd axi_mst_wr} -rule {W287b} \
    -comment "arbiter grant_valid is unused at the master R/B mux; output intentionally left open."
