#include <sys/sysctl.h>
#include <pthread.h>
#include "Probe.h"
#include <dirent.h>
#include <sys/attr.h>
#include <sys/vnode.h>
#include <stddef.h>
#include <stdlib.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>
#include <mach/mach.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <string.h>
#include <errno.h>
#include <time.h>
#include <stdio.h>
#include <limits.h>
#include <CoreFoundation/CoreFoundation.h>
#include <libproc.h>
#include <sys/resource.h>

// Walk relative to open directories. Don't follow aliases across filesystems.
typedef struct {
    CleanPathObserver cleanPath;
    uint64_t lastPath;
    DiskProgressObserver observer;
    DiskChildObserver child;
    int64_t bytes;
    uint64_t files, start, budget;
    int depth, expired, analyze;
} DiskProgress;
// Analyze reads the volume's allocation attribute in directory-sized batches.
// Keep the stat walker for other operations and filesystems without bulk reads.
#pragma pack(push, 4)
typedef struct {
    uint32_t length;
    attribute_set_t returned;
    attrreference_t name;
    dev_t device;
    fsobj_type_t type;
    uint32_t flags;
    uint64_t inode;
    uint32_t links;
    off_t allocation;
} DiskEntry;
#pragma pack(pop)

enum { DiskPageSize = 16384 };
typedef struct {
    char *data;
    size_t offset;
    int remaining;
    int started;
} DiskPage;

// Return 1 for a row, 0 at EOF, -1 on an unsupported first read, -2 on
// failure after progress. Never restart an already counted directory.
static int nextDiskEntry(int fd, DiskPage *page, const char **name, struct stat *s) {
    const uint32_t common = ATTR_CMN_NAME | ATTR_CMN_DEVID | ATTR_CMN_OBJTYPE |
                            ATTR_CMN_FLAGS | ATTR_CMN_FILEID;
    const uint32_t file = ATTR_FILE_LINKCOUNT | ATTR_FILE_ALLOCSIZE;
    if (page->remaining == 0) {
        struct attrlist attributes = {
            .bitmapcount = ATTR_BIT_MAP_COUNT,
            .commonattr = ATTR_CMN_RETURNED_ATTRS | common,
            .fileattr = file
        };
        int count = getattrlistbulk(fd, &attributes, page->data, DiskPageSize, FSOPT_PACK_INVAL_ATTRS);
        if (count < 0) return page->started ? -2 : -1;
        if (count == 0) return 0;
        page->remaining = count;
        page->offset = 0;
        page->started = 1;
    }
    size_t available = DiskPageSize - page->offset;
    if (available < sizeof(DiskEntry)) return -2;
    DiskEntry entry;
    const char *record = page->data + page->offset;
    memcpy(&entry, record, sizeof(entry));
    if (entry.length < offsetof(DiskEntry, links) || entry.length > available ||
        !(entry.returned.commonattr & ATTR_CMN_NAME) || entry.name.attr_dataoffset < 0)
        return -2;
    size_t start = offsetof(DiskEntry, name) + (size_t)entry.name.attr_dataoffset;
    if (start >= entry.length || entry.name.attr_length > entry.length - start ||
        !memchr(record + start, 0, entry.name.attr_length)) return -2;
    *name = record + start;
    page->offset += entry.length;
    page->remaining--;
    if ((entry.returned.commonattr & common) != common ||
        (entry.type == VREG && (entry.length < sizeof(entry) ||
         (entry.returned.fileattr & file) != file || entry.allocation < 0))) {
        return fstatat(fd, *name, s, AT_SYMLINK_NOFOLLOW) == 0 ? 1 : -3;
    }
    s->st_mode = entry.type == VDIR ? S_IFDIR : entry.type == VREG ? S_IFREG : 0;
    s->st_dev = entry.device;
    s->st_flags = entry.flags;
    s->st_ino = entry.inode;
    s->st_nlink = entry.links > 1 ? 2 : 1;
    s->st_blocks = entry.type == VREG ? entry.allocation / 512 : 0;
    return 1;
}

static int64_t walk(int scope, int fd, dev_t device, CFMutableSetRef seen, int *partial, int (*cancelled)(void),void *context,LargeFileObserver observer,RelatedCounts *counts,DiskProgress *progress) {
    if (fd < 0) { *partial = 1; return 0; }
    DiskPage page = {0};
    if (progress && progress->analyze) page.data = malloc(DiskPageSize);
    DIR *dir = NULL;
    if (counts) counts->folders++;
    int64_t total = 0;
    struct dirent *entry;
    // Sample on directory entry even if the parent sampled only a few names ago.
    unsigned entries = 0;
    for (;;) {
        if (progress && progress->budget && (progress->expired ||
            ((entries++ & 255) == 0 &&
             clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - progress->start >= progress->budget))) {
            progress->expired = 1;
            *partial = 1;
            break;
        }
        if (cancelled && cancelled()) { *partial = 1; break; }
        const char *name = NULL;
        struct stat s;
        if (page.data) {
            int result = nextDiskEntry(fd, &page, &name, &s);
            if (result == 0) break;
            if (result == -2) { *partial = 1; break; }
            if (result == -3) { *partial = 1; continue; }
            if (result == -1) { free(page.data); page.data = NULL; }
        }
        if (!page.data) {
            if (!dir && !(dir = fdopendir(fd))) { *partial = 1; break; }
            errno = 0;
            entry = readdir(dir);
            if (!entry) {
                if (errno) *partial = 1;
                break;
            }
            name = entry->d_name;
        }
        if (!strcmp(name, ".") || !strcmp(name, "..")) continue;
        // Sample the open directory without resolving every entry or doing a second walk.
        if (progress && progress->cleanPath && (entries++ & 127) == 0) {
            uint64_t now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
            if (now - progress->lastPath >= 100000000) {
                progress->lastPath = now;
                char parent[PATH_MAX], path[PATH_MAX];
                if (fcntl(fd, F_GETPATH, parent) == 0 &&
                    snprintf(path, sizeof(path), "%s/%s", parent, name) < (int)sizeof(path))
                    progress->cleanPath(context, path);
            }
        }
        // Only Analyze's limited-access overview uses these boundaries.
        // Match direct children of the actual home and Library, never arbitrary basenames.
        if ((scope == AnalyzeHome && (!strcmp(name, "Desktop") || !strcmp(name, "Documents") ||
             !strcmp(name, "Downloads"))) ||
            (scope == AnalyzeLibrary && (!strcmp(name, "Containers") || !strcmp(name, "Group Containers") ||
             !strcmp(name, "CloudStorage") || !strcmp(name, "Mobile Documents")))) {
            *partial = 1;
            continue;
        }
        if (!page.data && fstatat(fd, name, &s, AT_SYMLINK_NOFOLLOW)) { *partial = 1; continue; }
        // Never open an unmaterialized File Provider directory during a size walk.
        if (scope == AnalyzePictures && S_ISDIR(s.st_mode)) {
            const char *suffix = strrchr(name, '.');
            if (suffix && !strcasecmp(suffix, ".photoslibrary")) {
                *partial = 1;
                continue;
            }
        }
        if (s.st_flags & SF_DATALESS) { *partial = 1; continue; }
        if (s.st_dev != device) { *partial = 1; continue; }
        if (S_ISDIR(s.st_mode)) {
            if (progress) progress->depth++;
            int64_t subtotal = walk(scope == AnalyzeHome && !strcmp(name, "Library") ? AnalyzeLibrary :
                          scope == AnalyzeHome && !strcmp(name, "Pictures") ? AnalyzePictures : AnalyzeOrdinary,
                          openat(fd,name,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC),device,seen,partial,cancelled,context,observer,counts,progress);
            total += subtotal;
            if (progress && --progress->depth == 0 && progress->child && !progress->expired)
                progress->child(context, name, s.st_ino, subtotal);
        } else if (counts && !S_ISREG(s.st_mode)) {
            // Related-file counts include directory entries such as sockets and
            // symlinks. Never open them, follow a target or charge target bytes.
            counts->files++;
        }
        else if (S_ISREG(s.st_mode)) {
            if (counts) counts->files++;
            // All entries belong to the same device. Store the inode as an opaque key.
            if (s.st_nlink > 1) {
                const void *key = (const void *)(uintptr_t)s.st_ino;
                if (CFSetContainsValue(seen,key)) continue;
                CFSetAddValue(seen,key);
            }
            int64_t bytes = s.st_blocks * 512;
            total += bytes;
            if (progress) {
                progress->bytes += bytes;
                if (progress->observer && ++progress->files % 8192 == 0) progress->observer(context,progress->bytes);
            }
            if(observer && bytes >= 100000000) {
                char parent[PATH_MAX], path[PATH_MAX];
                if(fcntl(fd,F_GETPATH,parent)==0 && snprintf(path,sizeof(path),"%s/%s",parent,name)<(int)sizeof(path))
                    observer(context,path,bytes);
            }
        }
    }
    free(page.data);
    if (dir) closedir(dir); else close(fd);
    return total;
}
int64_t footprint(const char *path, int *partial, int (*cancelled)(void)) {
    return diskFootprint(path,partial,cancelled,NULL,NULL);
}
static int64_t measurePath(int scope,const char *path,int *partial,int (*cancelled)(void),void *context,LargeFileObserver observer,RelatedCounts *counts,DiskProgress *progress) {
    struct stat s;
    if (lstat(path,&s) || (s.st_flags & SF_DATALESS)) { *partial = 1; return 0; }
    if (S_ISDIR(s.st_mode)) {
        CFMutableSetRef seen = CFSetCreateMutable(NULL,0,NULL);
        int64_t total = walk(scope,open(path,O_RDONLY|O_DIRECTORY|O_NOFOLLOW|O_CLOEXEC),s.st_dev,seen,partial,cancelled,context,observer,counts,progress);
        CFRelease(seen);
        return total;
    }
    if (counts && S_ISREG(s.st_mode)) {
        counts->files = 1;
        return s.st_size;
    }
    if(observer && S_ISREG(s.st_mode) && s.st_blocks * 512 >= 100000000) observer(context,path,s.st_blocks * 512);
    return S_ISREG(s.st_mode) ? s.st_blocks * 512 : 0;
}
int64_t diskFootprint(const char *path,int *partial,int (*cancelled)(void),void *context,LargeFileObserver observer) {
    return measurePath(AnalyzeOrdinary,path,partial,cancelled,context,observer,NULL,NULL);
}
int64_t cleanFootprint(const char *path,int *partial,int (*cancelled)(void),void *context,CleanPathObserver callback) {
    DiskProgress progress = {.cleanPath=callback, .lastPath=clock_gettime_nsec_np(CLOCK_UPTIME_RAW)};
    return measurePath(AnalyzeOrdinary,path,partial,cancelled,context,NULL,NULL,&progress);
}
int64_t progressiveDiskFootprint(const char *path,int scope,int *partial,int (*cancelled)(void),void *context,LargeFileObserver observer,DiskProgressObserver callback,DiskChildObserver child,uint64_t budgetNS,int *expired) {
    DiskProgress progress = {.analyze=1, .observer=callback, .child=child, .start=clock_gettime_nsec_np(CLOCK_UPTIME_RAW), .budget=budgetNS};
    int64_t bytes = measurePath(scope,path,partial,cancelled,context,observer,NULL,&progress);
    *expired = progress.expired;
    return bytes;
}
int64_t relatedFootprint(const char *path, int *partial, int (*cancelled)(void), RelatedCounts *counts) {
    *counts = (RelatedCounts){0};
    return measurePath(AnalyzeOrdinary,path,partial,cancelled,NULL,NULL,counts,NULL);
}
// Independent tick baselines for the menu label, panel, dashboard and diagnostics.
double cpuUsage(int stream) {
    if (stream < 0 || stream >= 4) return -1;
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    pthread_mutex_lock(&lock);
    static host_cpu_load_info_data_t history[4];
    host_cpu_load_info_data_t prev = history[stream];
    host_cpu_load_info_data_t cur;
    mach_msg_type_number_t count = HOST_CPU_LOAD_INFO_COUNT;
    if (host_statistics(mach_host_self(),HOST_CPU_LOAD_INFO,(host_info_t)&cur,&count)) {
        pthread_mutex_unlock(&lock);
        return -1;
    }
    double total=0, idle=cur.cpu_ticks[CPU_STATE_IDLE]-prev.cpu_ticks[CPU_STATE_IDLE];
    for(int i=0;i<CPU_STATE_MAX;i++) total+=cur.cpu_ticks[i]-prev.cpu_ticks[i];
    history[stream]=cur;
    pthread_mutex_unlock(&lock);
    return total ? 100*(1-idle/total) : 0;
}
MemoryDetails memoryDetails(void) {
    vm_statistics64_data_t vm;
    mach_msg_type_number_t count=HOST_VM_INFO64_COUNT;
    mach_port_t host=mach_host_self();
    kern_return_t result=host_statistics64(host,HOST_VM_INFO64,(host_info64_t)&vm,&count);
    mach_port_deallocate(mach_task_self(),host);
    if (result) return (MemoryDetails){0};
    int64_t page=vm_page_size;
    return (MemoryDetails){vm.active_count*page,vm.wire_count*page,vm.compressor_page_count*page,
        vm.inactive_count*page,vm.free_count*page,vm.internal_page_count*page,vm.purgeable_count*page};
}
double memoryUsage(void) {
    MemoryDetails m=memoryDetails();
    return (double)((m.anonymous>m.purgeable ? m.anonymous-m.purgeable : 0)+m.wired+m.compressed);
}
#include <net/if_mib.h>
// A busy link must not hide a reset on another interface.
int trafficContinuous(Traffic old, Traffic next) {
    if (old.count != next.count || old.count > 32) return 0;
    for (unsigned i = 0; i < old.count; ++i) {
        LinkBytes a = old.links[i];
        unsigned j = 0;
        while (j < next.count && next.links[j].index != a.index) ++j;
        if (j == next.count || next.links[j].received < a.received ||
            next.links[j].sent < a.sent) return 0;
    }
    return 1;
}
Traffic traffic(void) {
    Traffic value = {0};
    struct if_nameindex *names = if_nameindex();
    if (!names) return value;
    for (struct if_nameindex *it = names; it->if_index; ++it) {
        if (!it->if_name || strncmp(it->if_name, "en", 2)) continue;
        int mib[] = {CTL_NET, PF_LINK, NETLINK_GENERIC, IFMIB_IFDATA, (int)it->if_index, IFDATA_GENERAL};
        struct ifmibdata counter;
        size_t length = sizeof(counter);
        if (sysctl(mib, 6, &counter, &length, NULL, 0) != 0 || length < sizeof(counter) ||
            strncmp(counter.ifmd_name, it->if_name, IFNAMSIZ)) {
            if_freenameindex(names);
            return (Traffic){0};
        }
        if (value.count >= sizeof(value.links) / sizeof(value.links[0]) ||
            UINT64_MAX - value.received < counter.ifmd_data.ifi_ibytes ||
            UINT64_MAX - value.sent < counter.ifmd_data.ifi_obytes) {
            if_freenameindex(names);
            return (Traffic){0};
        }
        value.links[value.count++] = (LinkBytes){
            counter.ifmd_data.ifi_ibytes, counter.ifmd_data.ifi_obytes, it->if_index
        };
        value.received += counter.ifmd_data.ifi_ibytes;
        value.sent += counter.ifmd_data.ifi_obytes;
        if (it->if_index < 64) value.interfaces |= UINT64_C(1) << it->if_index;
        else value.interfaces ^= UINT64_C(0x9e3779b97f4a7c15) * it->if_index;
    }
    if_freenameindex(names);
    return value;
}
uint64_t networkBytes(void) {
    Traffic t=traffic();
    return t.received+t.sent;
}

#include <IOKit/IOKitLib.h>
#include <math.h>

// Read-only SMC request layout. Only query metadata and current readings.
typedef struct {
    uint32_t key;
    uint8_t version[6];
    uint16_t limitsVersion, limitsLength;
    uint32_t limits[3];
    struct {uint32_t size, type; uint8_t attributes;} info;
    uint8_t result, status, operation;
    uint32_t index;
    uint8_t bytes[32];
} SMCRequest;
static double reading(io_connect_t c, const char *name) {
    SMCRequest in = {0}, out = {0};
    size_t n = sizeof(out);
    for (int i=0;i<4;i++) in.key = in.key*256 + (unsigned char)name[i];
    in.operation = 9;
    if (IOConnectCallStructMethod(c,2,&in,sizeof(in),&out,&n) || out.result || !out.info.size || out.info.size>32) return 0;
    in.info=out.info;
    in.operation=5;
    n=sizeof(out);
    if (IOConnectCallStructMethod(c,2,&in,sizeof(in),&out,&n) || out.result) return 0;
    if (in.info.type==0x75693820 && in.info.size==1) return out.bytes[0];
    if (in.info.type==0x666c7420 && in.info.size==4) {
        float f;
        memcpy(&f,out.bytes,4);
        return isfinite(f) && f>=0 && f<20000 ? f : 0;
    }
    if (in.info.type==0x73703738) return out.bytes[0]+out.bytes[1]/256.;
    if (in.info.type==0x66706532) return out.bytes[0]*64+out.bytes[1]/4.;
    return 0;
}
static double averageSensors(io_connect_t c,const char **keys,double *peak){
    double sum=0;
    int count=0;
    for(int i=0;keys[i];i++) {
        double t=reading(c,keys[i]);
        if(t>5 && t<130) {sum+=t;count++;if(peak && t>*peak)*peak=t;}
    }
    return count ? sum/count : 0;
}
SensorValues readSensors(void){
    SensorValues values={0};
    io_service_t service=IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"));
    if (!service) return values;
    io_connect_t c=0;
    kern_return_t result=IOServiceOpen(service,mach_task_self(),0,&c);
    IOObjectRelease(service);
    if(result) return values;
    const char *cpu[]={"Tp01","Tp05","Tp09","Tp0D","Tp0X","Tp0b","Tp0f","Tp0j","Tp1h","Tp1t","Tp1p","Tp1l","Te05","Te0L","Te0P","Te0S","TC0P",NULL};
    const char *gpu[]={"Tg0f","Tg0n","Tg0r","Tg05","Tg0D","Tg0L","Tg0T","Tg0b","Tg0j","Tg0R","Tg0X","TG0P",NULL};
    values.cpu=averageSensors(c,cpu,&values.cpuMax);
    values.gpu=averageSensors(c,gpu,NULL);
    const char *storage[]={"TH0B","TH0T",NULL};
    const char *wifi[]={"TW0P",NULL};
    values.storage=averageSensors(c,storage,NULL);
    values.wifi=averageSensors(c,wifi,NULL);
    values.fanCount=(int)reading(c,"FNum");
    values.rpm=reading(c,"F0Ac");
    values.maxRPM=reading(c,"F0Mx");
    IOServiceClose(c);
    return values;
}

int processShortName(int pid, char *name, int capacity) {
    int mib[] = { CTL_KERN, KERN_PROC, KERN_PROC_PID, pid };
    struct kinfo_proc info = {0};
    size_t size = sizeof(info);
    if (!name || capacity <= 0 || pid <= 0 ||
        sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size != sizeof(info)) return 0;
    size_t length = strnlen(info.kp_proc.p_comm, sizeof(info.kp_proc.p_comm));
    if (!length || length >= (size_t)capacity) return 0;
    memcpy(name, info.kp_proc.p_comm, length);
    name[length] = 0;
    return 1;
}

int64_t processMemory(int pid){
    struct rusage_info_v2 usage = {0};
    if(proc_pid_rusage(pid,RUSAGE_INFO_V2,(rusage_info_t *)&usage)!=0) return 0;
    return usage.ri_phys_footprint;
}

// Compare per-core tick counters between dashboard samples.
int coreUsage(double *values, int capacity, int stream) {
    if (stream < 0 || stream >= 4) return 0;
    static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;
    static processor_cpu_load_info_data_t history[4][256];
    processor_cpu_load_info_t previous = history[stream];
    natural_t count = 0;
    processor_info_array_t info = NULL;
    mach_msg_type_number_t words = 0;
    pthread_mutex_lock(&lock);
    if (host_processor_info(mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &count, &info, &words)) {
        pthread_mutex_unlock(&lock);
        return 0;
    }
    processor_cpu_load_info_t now = (processor_cpu_load_info_t)info;
    int limit = MIN(MIN((int)count,capacity),256);
    for (int i=0;i<limit;i++) {
        double total=0;
        for (int j=0;j<CPU_STATE_MAX;j++)
            total += now[i].cpu_ticks[j]-previous[i].cpu_ticks[j];
        double idle=now[i].cpu_ticks[CPU_STATE_IDLE]-previous[i].cpu_ticks[CPU_STATE_IDLE];
        values[i] = total ? 100*(1-idle/total) : 0;
        previous[i]=now[i];
    }
    vm_deallocate(mach_task_self(),(vm_address_t)info,words*sizeof(integer_t));
    pthread_mutex_unlock(&lock);
    return limit;
}

int64_t processEnergy(int pid, uint64_t *started) {
    return processSample(pid, started, NULL);
}

int64_t processSample(int pid, uint64_t *started, uint64_t *cpuTicks) {
    struct rusage_info_v6 usage = {0};
    if (proc_pid_rusage(pid,RUSAGE_INFO_V6,(rusage_info_t *)&usage)) return -1;
    *started = usage.ri_proc_start_abstime;
    if (cpuTicks) *cpuTicks = usage.ri_user_time + usage.ri_system_time;
    return usage.ri_energy_nj;
}

DiskTraffic diskTraffic(void) {
    DiskTraffic total = {0};
    io_iterator_t iterator;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDriver"), &iterator) != KERN_SUCCESS) return total;
    io_object_t device;
    while ((device = IOIteratorNext(iterator))) {
        CFTypeRef stats = IORegistryEntryCreateCFProperty(device, CFSTR("Statistics"), kCFAllocatorDefault, 0);
        if (stats && CFGetTypeID(stats) == CFDictionaryGetTypeID()) {
            CFNumberRef read = CFDictionaryGetValue(stats, CFSTR("Bytes (Read)"));
            CFNumberRef written = CFDictionaryGetValue(stats, CFSTR("Bytes (Write)"));
            int64_t value;
            if (read && CFGetTypeID(read)==CFNumberGetTypeID() && CFNumberGetValue(read,kCFNumberSInt64Type,&value)) total.read += value;
            if (written && CFGetTypeID(written)==CFNumberGetTypeID() && CFNumberGetValue(written,kCFNumberSInt64Type,&value)) total.written += value;
        }
        if (stats) CFRelease(stats);
        IOObjectRelease(device);
    }
    IOObjectRelease(iterator);
    return total;
}

int inspectTask(int pid, ProcessSnapshot *result, char *path, char *directory, int capacity) {
    if (pid <= 0 || capacity < PROC_PIDPATHINFO_MAXSIZE) return 0;
    struct proc_taskallinfo info = {0};
    if (proc_pidinfo(pid, PROC_PIDTASKALLINFO, 0, &info, sizeof info) != sizeof info) return 0;
    result->parent = info.pbsd.pbi_ppid;
    result->owner = info.pbsd.pbi_uid;
    result->threads = info.ptinfo.pti_threadnum;
    result->start = info.pbsd.pbi_start_tvsec;
    result->micros = info.pbsd.pbi_start_tvusec;
    result->descriptors = -1;
    result->descriptorCapacity = -1;
    int bytes = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (bytes > 0 && bytes < 16*1024*1024) {
        result->descriptorCapacity = bytes / sizeof(struct proc_fdinfo);
        void *fds = malloc(bytes);
        if (fds) {
            int count = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, fds, bytes);
            if (count >= 0) result->descriptors = count / sizeof(struct proc_fdinfo);
            free(fds);
        }
    }
    struct rusage_info_v2 io = {0};
    result->ioAvailable = proc_pid_rusage(pid,RUSAGE_INFO_V2,(rusage_info_t *)&io) == 0;
    result->readBytes = io.ri_diskio_bytesread;
    result->writtenBytes = io.ri_diskio_byteswritten;
    if (proc_pidpath(pid, path, capacity) <= 0) path[0] = 0;
    struct proc_vnodepathinfo paths = {0};
    if (proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &paths, sizeof paths) == sizeof paths)
        strlcpy(directory, paths.pvi_cdir.vip_path, capacity);
    return 1;
}

int trafficExecutable(int pid, char *buffer, int capacity) {
    return pid > 0 && capacity >= PROC_PIDPATHINFO_MAXSIZE && proc_pidpath(pid, buffer, capacity) > 0;
}

// macOS exposes energy counters on some machines. Resolve at runtime so
// machines without these interfaces can still use all other Status metrics.
#include <dlfcn.h>
static CFDictionaryRef copyReport(void *lib, CFStringRef group, CFStringRef subgroup) {
    CFDictionaryRef (*copy)(CFStringRef,CFStringRef,uint64_t,uint64_t,uint64_t) = dlsym(lib, "IOReportCopyChannelsInGroup");
    CFTypeRef (*subscribe)(void*,CFDictionaryRef,CFDictionaryRef*,uint64_t,CFTypeRef) = dlsym(lib, "IOReportCreateSubscription");
    CFDictionaryRef (*sample)(CFTypeRef,CFDictionaryRef,CFTypeRef) = dlsym(lib, "IOReportCreateSamples");
    CFDictionaryRef channels = NULL, selected = NULL, readings = NULL;
    CFTypeRef subscription = NULL;
    if (!copy || !subscribe || !sample) goto done;
    channels = copy(group, subgroup, 0, 0, 0);
    if (!channels) goto done;
    subscription = subscribe(NULL, channels, &selected, 0, NULL);
    if (!subscription) goto done;
    readings = sample(subscription, channels, NULL);
done:
    if (selected) CFRelease(selected);
    if (subscription) CFRelease(subscription);
    if (channels) CFRelease(channels);
    return readings;
}

ChipEnergy chipEnergy(void) {
    ChipEnergy result = {-1, -1, -1, -1};
    void *lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!lib) return result;
    CFStringRef (*name)(CFTypeRef) = dlsym(lib, "IOReportChannelGetChannelName");
    CFStringRef (*unit)(CFTypeRef) = dlsym(lib, "IOReportChannelGetUnitLabel");
    int64_t (*value)(CFTypeRef,int) = dlsym(lib, "IOReportSimpleGetIntegerValue");
    CFDictionaryRef readings = NULL;
    if (!name || !unit || !value) goto done;
    readings = copyReport(lib, CFSTR("Energy Model"), NULL);
    if (!readings) goto done;
    CFArrayRef rows = CFDictionaryGetValue(readings, CFSTR("IOReportChannels"));
    if (!rows || CFGetTypeID(rows) != CFArrayGetTypeID()) goto done;
    for (CFIndex i = 0; i < CFArrayGetCount(rows); ++i) {
        CFTypeRef row = CFArrayGetValueAtIndex(rows, i);
        if (CFGetTypeID(row) != CFDictionaryGetTypeID()) continue;
        CFStringRef key = name(row);
        if (!key) continue;
        double *out = NULL;
        if (CFEqual(key, CFSTR("CPU Energy"))) out = &result.cpu;
        else if (CFEqual(key, CFSTR("GPU Energy"))) out = &result.gpu;
        else if (CFEqual(key, CFSTR("DRAM"))) out = &result.dram;
        else if (CFEqual(key, CFSTR("ANE"))) out = &result.ane;
        if (!out) continue;
        CFStringRef label = unit(row);
        if (!label) continue;
        int64_t raw = value(row, 0);
        if (raw < 0) continue;
        if (CFEqual(label, CFSTR("mJ"))) *out = raw / 1e3;
        else if (CFEqual(label, CFSTR("uJ"))) *out = raw / 1e6;
        else if (CFEqual(label, CFSTR("nJ"))) *out = raw / 1e9;
        else if (CFEqual(label, CFSTR("J"))) *out = raw;
    }
done:
    if (readings) CFRelease(readings);
    dlclose(lib);
    return result;
}

static int (*appForProcess)(int);
static void resolveAppLookup(void) {
    appForProcess = dlsym(RTLD_DEFAULT, "responsibility_get_pid_responsible_for_pid");
}
int responsibleApp(int pid) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, resolveAppLookup);
    return appForProcess && pid > 0 ? appForProcess(pid) : -1;
}

// Pair active performance-state residency with the M2 frequency table.
// Ignore idle time and refuse rows whose state indices cannot be mapped.
static ClockTotals clockTotals(void *lib, CFDictionaryRef report, io_registry_entry_t pmgr,
                               CFStringRef property, const char *prefix, int gpu) {
    ClockTotals totals = {0};
    CFStringRef (*name)(CFTypeRef) = dlsym(lib,"IOReportChannelGetChannelName");
    int (*count)(CFTypeRef) = dlsym(lib,"IOReportStateGetCount");
    CFStringRef (*state)(CFTypeRef,int) = dlsym(lib,"IOReportStateGetNameForIndex");
    int64_t (*ticks)(CFTypeRef,int) = dlsym(lib,"IOReportStateGetResidency");
    if (!report || !count || !state || !ticks || !name) return totals;
    CFArrayRef rows = CFDictionaryGetValue(report, CFSTR("IOReportChannels"));
    if (!rows || CFGetTypeID(rows) != CFArrayGetTypeID()) return totals;
    CFDataRef table = IORegistryEntryCreateCFProperty(pmgr, property, NULL, 0);
    if (!table) return totals;
    if (CFGetTypeID(table) != CFDataGetTypeID() || CFDataGetLength(table)%8) goto end;
    for (CFIndex i = 0; i < CFArrayGetCount(rows); ++i) {
        CFTypeRef row = CFArrayGetValueAtIndex(rows, i);
        if (CFGetTypeID(row) != CFDictionaryGetTypeID()) continue;
        CFStringRef key = name(row);
        char text[48];
        if (!key || !CFStringGetCString(key,text,sizeof(text),kCFStringEncodingUTF8)) continue;
        if (gpu ? strcmp(text,prefix)!=0 : (strncmp(text,prefix,4) || text[4]<'0' || text[4]>'9')) continue;
        int n = count(row);
        if (n < 2 || n > 64) continue;
        for (int j = 0; j < n; ++j) {
            CFStringRef label = state(row,j);
            if (!label || !CFStringGetCString(label,text,sizeof(text),kCFStringEncodingUTF8)) continue;
            int index = -1;
            if (sscanf(text, gpu ? "P%d" : "V%d", &index)!=1 || index < 0) continue;
            int64_t elapsed = ticks(row,j);
            if (elapsed <= 0) continue;
            if (index >= CFDataGetLength(table)/8) goto invalid;
            uint32_t hz;
            memcpy(&hz, CFDataGetBytePtr(table) + 8*index, sizeof(hz));
            if (hz < 100000000) goto invalid;
            totals.weighted += (hz / 1e9) * elapsed;
            totals.ticks += elapsed;
        }
    }
    goto end;
invalid:
    totals = (ClockTotals){0};
end:
    CFRelease(table);
    return totals;
}

ChipClocks chipClocks(void) {
    ChipClocks result = {0};
    io_registry_entry_t pmgr = IORegistryEntryFromPath(kIOMainPortDefault, "IODeviceTree:/arm-io/pmgr");
    if (!pmgr) return result;
    void *lib = dlopen("/usr/lib/libIOReport.dylib", RTLD_NOW | RTLD_LOCAL);
    if (lib) {
        CFDictionaryRef cpu = copyReport(lib,CFSTR("CPU Stats"),CFSTR("CPU Core Performance States"));
        CFDictionaryRef gpu = copyReport(lib,CFSTR("GPU Stats"),NULL);
        result.efficiency = clockTotals(lib,cpu,pmgr,CFSTR("voltage-states1-sram"),"ECPU",0);
        result.performance = clockTotals(lib,cpu,pmgr,CFSTR("voltage-states5-sram"),"PCPU",0);
        result.gpu = clockTotals(lib,gpu,pmgr,CFSTR("voltage-states9"),"GPUPH",1);
        if (cpu) CFRelease(cpu);
        if (gpu) CFRelease(gpu);
        dlclose(lib);
    }
    IOObjectRelease(pmgr);
    return result;
}
