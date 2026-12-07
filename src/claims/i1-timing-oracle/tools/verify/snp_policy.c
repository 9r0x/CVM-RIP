#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/ioctl.h>
#include <unistd.h>
#include <linux/sev-guest.h>

int main(void) {
    struct snp_report_req  req  = { .vmpl = 0 };
    struct snp_report_resp resp;
    struct snp_guest_request_ioctl gio = {
        .msg_version = 1,
        .req_data    = (uint64_t)(uintptr_t)&req,
        .resp_data   = (uint64_t)(uintptr_t)&resp,
    };
    int fd = open("/dev/sev-guest", O_RDWR);
    if (fd < 0) { perror("open /dev/sev-guest"); return 1; }
    if (ioctl(fd, SNP_GET_REPORT, &gio) < 0) {
        perror("SNP_GET_REPORT");
        fprintf(stderr, "fw_error=0x%x vmm_error=0x%x\n",
                gio.fw_error, gio.vmm_error);
        return 1;
    }
    uint32_t status      = *(uint32_t *)(resp.data + 0);
    uint32_t report_size = *(uint32_t *)(resp.data + 4);
    uint64_t policy      = *(uint64_t *)(resp.data + 40);
    printf("status=%u report_size=%u\n", status, report_size);
    printf("policy=0x%llx  DEBUG(bit19)=%d  SMT(bit16)=%d\n",
           (unsigned long long)policy,
           !!(policy & (1ULL << 19)),
           !!(policy & (1ULL << 16)));
    return 0;
}
