/* K230 AI harness: MMZ shim helpers.
 *
 * The nncase RT-Smart runtime allocates its shared tensors through the
 * vendor MMZ API (kd_mpi_sys_mmz_alloc_cached).  The harness replaces that
 * driver with a bump arena mapped from /dev/mem so the KPU sees the same
 * physical bytes the CPU writes.
 */
#ifndef K230_AI_MMZ_SHIM_H
#define K230_AI_MMZ_SHIM_H

#ifdef __cplusplus
extern "C" {
#endif

/* Physical address of a pointer inside the shim arena, or 0 if outside. */
unsigned long long mmz_shim_phys(const void *virt);

/* Arena geometry (diagnostics). */
unsigned long long mmz_shim_base(void);
unsigned long long mmz_shim_size(void);

/* Fixed output-scratch window: the harness copies the input/output tensors
 * here so the simulator's --dump-mem-bin can export them from a known
 * physical address. */
unsigned long long mmz_shim_scratch_base(void);
unsigned long long mmz_shim_scratch_size(void);
void *mmz_shim_scratch_ptr(void);

#ifdef __cplusplus
}
#endif

#endif
