#include <stdint.h>
typedef struct { int64_t files, folders; } RelatedCounts;
int64_t relatedFootprint(const char *path, int *partial, int (*cancelled)(void), RelatedCounts *counts);
int64_t footprint(const char *path, int *partial, int (*cancelled)(void));
typedef void (*CleanPathObserver)(void *, const char *);
int64_t cleanFootprint(const char *path, int *partial, int (*cancelled)(void), void *context, CleanPathObserver callback);
double cpuUsage(int stream);
double memoryUsage(void);
uint64_t networkBytes(void);
typedef struct {double cpu, gpu, rpm, maxRPM, storage, wifi, cpuMax; int fanCount;} SensorValues;
SensorValues readSensors(void);

int processShortName(int pid, char *name, int capacity);
int64_t processMemory(int pid);
int coreUsage(double *values, int capacity, int stream);
int64_t processSample(int pid, uint64_t *started, uint64_t *cpuTicks);
int64_t processEnergy(int pid, uint64_t *started);
typedef struct { int64_t active, wired, compressed, inactive, freePages, anonymous, purgeable; } MemoryDetails;
MemoryDetails memoryDetails(void);
typedef struct { uint64_t received, sent; unsigned index; } LinkBytes;
typedef struct {
    uint64_t received, sent, interfaces;
    unsigned count;
    LinkBytes links[32];
} Traffic;
int trafficContinuous(Traffic old, Traffic next);
Traffic traffic(void);
typedef struct { int64_t read, written; } DiskTraffic;
DiskTraffic diskTraffic(void);
typedef void (*LargeFileObserver)(void *, const char *, int64_t);
int64_t diskFootprint(const char *path,int *partial,int (*cancelled)(void),void *context,LargeFileObserver observer);
typedef struct {
    int parent, owner, threads, descriptors, descriptorCapacity;
    uint64_t start, micros, readBytes, writtenBytes;
    int ioAvailable;
} ProcessSnapshot;
int inspectTask(int pid, ProcessSnapshot *result, char *path, char *directory, int capacity);
int trafficExecutable(int pid, char *buffer, int capacity);

// Cumulative energy in joules. Negative values indicate unavailable channels.
typedef struct { double cpu, gpu, dram, ane; } ChipEnergy;
ChipEnergy chipEnergy(void);
int responsibleApp(int pid);
typedef struct { double weighted, ticks; } ClockTotals;
typedef struct { ClockTotals efficiency, performance, gpu; } ChipClocks;
ChipClocks chipClocks(void);

typedef void (*DiskProgressObserver)(void *, int64_t);
enum { AnalyzeOrdinary, AnalyzeHome, AnalyzeLibrary, AnalyzePictures };
typedef void (*DiskChildObserver)(void *, const char *, uint64_t, int64_t);
int64_t progressiveDiskFootprint(const char *path,int scope,int *partial,int (*cancelled)(void),void *context,LargeFileObserver observer,DiskProgressObserver progress,DiskChildObserver child,uint64_t budgetNS,int *expired);
