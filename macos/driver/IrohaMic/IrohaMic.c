// いろはの仮想マイク「iroha mic」（2026-12-28）。
//
// 専用デバイス（試作の iroha mic・iroha key）の声を、いろは以外のアプリからもマイクとして使えるようにする
// オーディオ用プラグイン（AudioServerPlugIn）。/Library/Audio/Plug-Ins/HAL/IrohaMic.driver に置くと、
// macOS のオーディオの仕組み（coreaudiod）が専用のプロセスで読み込む。
//
// - 装置は入力だけの 1 つ（48kHz・モノラル・Float32）。出力は持たない
// - 音はいろは本体が独自のプロパティ 'iFed' に書き込む（IrohaMicDevice.swift）。値は
//   { "samples": Data（48kHz・16 ビット整数・モノラル）, "lead": 数（標本。読まれる位置よりどれだけ先に置くか） }
// - どのアプリも録音していない間に届いた音は捨てる。'iFed' を読み出しても空の値しか返さない（マイクの許可を
//   通らずに声を取り出せないようにするため）
// - 音が届いていない所は無音。声のキーを離している間は無音が流れる
//
// 入れ替えには管理者のパスワードが要るので、調整する値はなるべくいろは本体の側に置く。
// 直したら Info.plist の CFBundleVersion を上げる（設定画面が、入っているものより新しければ「更新」を出す）

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <string.h>

enum { kDevice = 2, kStream = 3 };

#define kFeed 'iFed'
#define kDeviceUID "dev.iroha.device.mic"
#define kRate 48000.0
#define kPeriod 16384u // 時刻の目印の間隔（10923 以上）
#define kRing 131072 // 約 2.7 秒。2 の累乗
#define kMaximumLead 24000 // 0.5 秒

static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER; // 下の 3 つと、書き込みどうしを守る。録音のスレッドは取らない
static UInt32 gClients;
static UInt64 gAnchor;
static UInt64 gSeed;
static Float64 gTicksPerFrame;

static float gRing[kRing];
static _Atomic SInt64 gEnd; // ここまで書いた（装置の時間軸での標本の位置）

// MARK: 音

static void ResetRing(void)
{
    memset(gRing, 0, sizeof gRing);
    atomic_store_explicit(&gEnd, 0, memory_order_release);
}

/// 届いた音を、いま読まれている位置の少し先に続けて置く
static void Feed(const SInt16* samples, CFIndex count, SInt64 lead)
{
    pthread_mutex_lock(&gLock);
    if (gClients > 0 && count > 0 && count <= kRing / 2) {
        SInt64 now = (SInt64)((Float64)(mach_absolute_time() - gAnchor) / gTicksPerFrame);
        SInt64 end = atomic_load_explicit(&gEnd, memory_order_relaxed);
        if (end < now) {
            // 発話の始まりか、音が間に合わなかったとき。前の終わりからここまでは無音にする
            SInt64 start = now + lead;
            for (SInt64 i = start - end > kRing ? start - kRing : end; i < start; i++) gRing[i & (kRing - 1)] = 0;
            end = start;
        }
        // 送る側の時計が速くて溜まりすぎたら捨てる
        if (end <= now + lead + kMaximumLead) {
            for (CFIndex i = 0; i < count; i++) gRing[(end + i) & (kRing - 1)] = (float)samples[i] / 32768.0f;
            atomic_store_explicit(&gEnd, end + count, memory_order_release);
        }
    }
    pthread_mutex_unlock(&gLock);
}

static void ReadRing(SInt64 start, UInt32 frames, float* out)
{
    SInt64 end = atomic_load_explicit(&gEnd, memory_order_acquire);
    for (UInt32 i = 0; i < frames; i++) {
        SInt64 at = start + i;
        out[i] = at >= 0 && at < end && at >= end - kRing ? gRing[at & (kRing - 1)] : 0;
    }
}

static OSStatus SetFeed(CFPropertyListRef value)
{
    if (value == NULL || CFGetTypeID(value) != CFDictionaryGetTypeID()) return kAudioHardwareIllegalOperationError;
    CFDataRef samples = CFDictionaryGetValue(value, CFSTR("samples"));
    CFNumberRef leadValue = CFDictionaryGetValue(value, CFSTR("lead"));
    if (samples == NULL || CFGetTypeID(samples) != CFDataGetTypeID()) return kAudioHardwareIllegalOperationError;
    SInt64 lead = 0;
    if (leadValue != NULL && CFGetTypeID(leadValue) == CFNumberGetTypeID()) {
        CFNumberGetValue(leadValue, kCFNumberSInt64Type, &lead);
    }
    lead = lead < 0 ? 0 : lead > kMaximumLead ? kMaximumLead : lead;
    Feed((const SInt16*)(const void*)CFDataGetBytePtr(samples), CFDataGetLength(samples) / (CFIndex)sizeof(SInt16), lead);
    return noErr;
}

// MARK: プロパティ

static const AudioStreamBasicDescription kFormat = {
    .mSampleRate = kRate,
    .mFormatID = kAudioFormatLinearPCM,
    .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
    .mBytesPerPacket = 4,
    .mFramesPerPacket = 1,
    .mBytesPerFrame = 4,
    .mChannelsPerFrame = 1,
    .mBitsPerChannel = 32,
};

/// 値を返す先。`data` が NULL なら大きさだけを求める
typedef struct {
    UInt32 capacity;
    UInt32* size;
    void* data;
} Output;

/// 決まった大きさの要素の並びを返す（入りきらなければ入る数だけ）
static OSStatus PutArray(Output out, const void* items, UInt32 itemSize, UInt32 count)
{
    if (out.data != NULL) {
        if (count > out.capacity / itemSize) count = out.capacity / itemSize;
        if (count > 0) memcpy(out.data, items, itemSize * count);
    }
    *out.size = itemSize * count;
    return noErr;
}

static OSStatus Put(Output out, const void* value, UInt32 size)
{
    if (out.data != NULL) {
        if (out.capacity < size) return kAudioHardwareBadPropertySizeError;
        memcpy(out.data, value, size);
    }
    *out.size = size;
    return noErr;
}

static OSStatus PutUInt32(Output out, UInt32 value) { return Put(out, &value, sizeof value); }

/// 文字列（受け取った側が解放するので、参照を 1 つ渡す。定数の文字列なので大きさだけのときも漏れない）
static OSStatus PutString(Output out, CFStringRef value)
{
    if (out.data != NULL) CFRetain(value);
    return Put(out, &value, sizeof value);
}

static Boolean IsInput(AudioObjectPropertyScope scope)
{
    return scope == kAudioObjectPropertyScopeGlobal || scope == kAudioObjectPropertyScopeInput;
}

static OSStatus GetPlugIn(
    const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, Output out)
{
    const AudioObjectID device = kDevice;
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return PutUInt32(out, kAudioObjectClassID);
    case kAudioObjectPropertyClass: return PutUInt32(out, kAudioPlugInClassID);
    case kAudioObjectPropertyOwner: return PutUInt32(out, kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer: return PutString(out, CFSTR("iroha"));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList: return PutArray(out, &device, sizeof device, 1);
    case kAudioPlugInPropertyBoxList: return PutArray(out, NULL, sizeof device, 0);
    case kAudioPlugInPropertyTranslateUIDToBox: return PutUInt32(out, kAudioObjectUnknown);
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        if (out.data == NULL) return PutUInt32(out, kAudioObjectUnknown);
        if (qualifierSize != sizeof(CFStringRef) || qualifier == NULL) return kAudioHardwareBadPropertySizeError;
        CFStringRef uid = *(const CFStringRef*)qualifier;
        return PutUInt32(out, uid != NULL && CFEqual(uid, CFSTR(kDeviceUID)) ? kDevice : kAudioObjectUnknown);
    }
    case kAudioPlugInPropertyResourceBundle: return PutString(out, CFSTR(""));
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus GetDevice(const AudioObjectPropertyAddress* address, Output out)
{
    const AudioObjectID device = kDevice, stream = kStream;
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return PutUInt32(out, kAudioObjectClassID);
    case kAudioObjectPropertyClass: return PutUInt32(out, kAudioDeviceClassID);
    case kAudioObjectPropertyOwner: return PutUInt32(out, kAudioObjectPlugInObject);
    case kAudioObjectPropertyName: return PutString(out, CFSTR("iroha mic"));
    case kAudioObjectPropertyManufacturer: return PutString(out, CFSTR("iroha"));
    case kAudioDevicePropertyDeviceUID: return PutString(out, CFSTR(kDeviceUID));
    case kAudioDevicePropertyModelUID: return PutString(out, CFSTR(kDeviceUID ".model"));
    case kAudioDevicePropertyTransportType: return PutUInt32(out, kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyRelatedDevices: return PutArray(out, &device, sizeof device, 1);
    case kAudioDevicePropertyClockDomain: return PutUInt32(out, 0);
    case kAudioDevicePropertyDeviceIsAlive: return PutUInt32(out, 1);
    case kAudioDevicePropertyDeviceIsRunning: {
        pthread_mutex_lock(&gLock);
        UInt32 running = gClients > 0;
        pthread_mutex_unlock(&gLock);
        return PutUInt32(out, running);
    }
    case kAudioDevicePropertyDeviceCanBeDefaultDevice: return PutUInt32(out, IsInput(address->mScope));
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: return PutUInt32(out, 0);
    case kAudioDevicePropertyIsHidden: return PutUInt32(out, 0);
    case kAudioDevicePropertyLatency:
    case kAudioDevicePropertySafetyOffset: return PutUInt32(out, 0);
    case kAudioObjectPropertyOwnedObjects:
    case kAudioDevicePropertyStreams: return PutArray(out, &stream, sizeof stream, IsInput(address->mScope) ? 1 : 0);
    case kAudioObjectPropertyControlList: return PutArray(out, NULL, sizeof device, 0);
    case kAudioDevicePropertyNominalSampleRate: {
        Float64 rate = kRate;
        return Put(out, &rate, sizeof rate);
    }
    case kAudioDevicePropertyAvailableNominalSampleRates: {
        AudioValueRange range = {kRate, kRate};
        return PutArray(out, &range, sizeof range, 1);
    }
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        UInt32 channels[2] = {1, 1};
        return Put(out, channels, sizeof channels);
    }
    case kAudioDevicePropertyPreferredChannelLayout: {
        AudioChannelLayout layout = {.mChannelLayoutTag = kAudioChannelLayoutTag_Mono};
        return Put(out, &layout, offsetof(AudioChannelLayout, mChannelDescriptions));
    }
    case kAudioDevicePropertyZeroTimeStampPeriod: return PutUInt32(out, kPeriod);
    case kAudioObjectPropertyCustomPropertyInfoList: {
        AudioServerPlugInCustomPropertyInfo info = {
            kFeed, kAudioServerPlugInCustomPropertyDataTypeCFPropertyList, kAudioServerPlugInCustomPropertyDataTypeNone};
        return PutArray(out, &info, sizeof info, 1);
    }
    case kFeed: {
        // 書き込み専用。読み出しには空の値を返す
        CFPropertyListRef empty = out.data != NULL ? CFDataCreate(NULL, NULL, 0) : NULL;
        OSStatus status = Put(out, &empty, sizeof empty);
        if (status != noErr && empty != NULL) CFRelease(empty);
        return status;
    }
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus GetStream(const AudioObjectPropertyAddress* address, Output out)
{
    switch (address->mSelector) {
    case kAudioObjectPropertyBaseClass: return PutUInt32(out, kAudioObjectClassID);
    case kAudioObjectPropertyClass: return PutUInt32(out, kAudioStreamClassID);
    case kAudioObjectPropertyOwner: return PutUInt32(out, kDevice);
    case kAudioObjectPropertyOwnedObjects: return PutArray(out, NULL, sizeof(AudioObjectID), 0);
    case kAudioStreamPropertyIsActive: return PutUInt32(out, 1);
    case kAudioStreamPropertyDirection: return PutUInt32(out, 1); // 1 = 入力
    case kAudioStreamPropertyTerminalType: return PutUInt32(out, kAudioStreamTerminalTypeMicrophone);
    case kAudioStreamPropertyStartingChannel: return PutUInt32(out, 1);
    case kAudioStreamPropertyLatency: return PutUInt32(out, 0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: return Put(out, &kFormat, sizeof kFormat);
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats: {
        AudioStreamRangedDescription format = {kFormat, {kRate, kRate}};
        return PutArray(out, &format, sizeof format, 1);
    }
    default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus GetAny(
    AudioObjectID object, const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, Output out)
{
    switch (object) {
    case kAudioObjectPlugInObject: return GetPlugIn(address, qualifierSize, qualifier, out);
    case kDevice: return GetDevice(address, out);
    case kStream: return GetStream(address, out);
    default: return kAudioHardwareBadObjectError;
    }
}

static Boolean IsSettable(AudioObjectID object, AudioObjectPropertySelector selector)
{
    if (object == kDevice) return selector == kFeed || selector == kAudioDevicePropertyNominalSampleRate;
    if (object == kStream) {
        return selector == kAudioStreamPropertyVirtualFormat || selector == kAudioStreamPropertyPhysicalFormat;
    }
    return false;
}

static Boolean HasProperty(
    AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid, const AudioObjectPropertyAddress* address)
{
    UInt32 size = 0;
    return address != NULL && GetAny(object, address, 0, NULL, (Output) {0, &size, NULL}) == noErr;
}

static OSStatus IsPropertySettable(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid,
    const AudioObjectPropertyAddress* address, Boolean* settable)
{
    if (address == NULL || settable == NULL) return kAudioHardwareIllegalOperationError;
    UInt32 size = 0;
    OSStatus status = GetAny(object, address, 0, NULL, (Output) {0, &size, NULL});
    if (status == noErr) *settable = IsSettable(object, address->mSelector);
    return status;
}

static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid,
    const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32* size)
{
    if (address == NULL || size == NULL) return kAudioHardwareIllegalOperationError;
    return GetAny(object, address, qualifierSize, qualifier, (Output) {0, size, NULL});
}

static OSStatus GetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid,
    const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 capacity,
    UInt32* size, void* data)
{
    if (address == NULL || size == NULL || data == NULL) return kAudioHardwareIllegalOperationError;
    return GetAny(object, address, qualifierSize, qualifier, (Output) {capacity, size, data});
}

static OSStatus SetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t pid,
    const AudioObjectPropertyAddress* address, UInt32 qualifierSize, const void* qualifier, UInt32 size, const void* data)
{
    if (address == NULL || data == NULL) return kAudioHardwareIllegalOperationError;
    UInt32 known = 0;
    OSStatus status = GetAny(object, address, 0, NULL, (Output) {0, &known, NULL});
    if (status != noErr) return status;
    if (!IsSettable(object, address->mSelector)) return kAudioHardwareUnsupportedOperationError;
    if (size != known) return kAudioHardwareBadPropertySizeError;
    if (address->mSelector == kFeed) return SetFeed(*(const CFPropertyListRef*)data);
    // 形式は 1 つだけ。同じものを選び直すのは受ける
    if (address->mSelector == kAudioDevicePropertyNominalSampleRate) {
        return *(const Float64*)data == kRate ? noErr : kAudioHardwareIllegalOperationError;
    }
    const AudioStreamBasicDescription* format = data;
    return format->mSampleRate == kRate && format->mFormatID == kFormat.mFormatID && format->mChannelsPerFrame == 1
            && format->mBitsPerChannel == 32
        ? noErr
        : kAudioDeviceUnsupportedFormatError;
}

// MARK: 録音

static OSStatus StartIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client)
{
    if (device != kDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    if (gClients++ == 0) {
        ResetRing();
        gAnchor = mach_absolute_time();
        gSeed++;
    }
    pthread_mutex_unlock(&gLock);
    return noErr;
}

static OSStatus StopIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client)
{
    if (device != kDevice) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    // 最後の 1 つが止めたら、残っている音を消す
    if (gClients > 0 && --gClients == 0) ResetRing();
    pthread_mutex_unlock(&gLock);
    return noErr;
}

/// 装置の時計は Mac の時計そのもの。始めた時刻から `kPeriod` 標本ごとの目印のうち、過ぎた最後のものを返す
static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client,
    Float64* sampleTime, UInt64* hostTime, UInt64* seed)
{
    if (device != kDevice) return kAudioHardwareBadObjectError;
    // gAnchor・gSeed は最初の StartIO でだけ変わり、録音のスレッドはそのあとに動き出す
    Float64 ticksPerPeriod = gTicksPerFrame * kPeriod;
    UInt64 count = (UInt64)((Float64)(mach_absolute_time() - gAnchor) / ticksPerPeriod);
    *sampleTime = (Float64)(count * kPeriod);
    *hostTime = gAnchor + (UInt64)((Float64)count * ticksPerPeriod);
    *seed = gSeed;
    return noErr;
}

static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client,
    UInt32 operation, Boolean* willDo, Boolean* inPlace)
{
    if (device != kDevice) return kAudioHardwareBadObjectError;
    if (willDo != NULL) *willDo = operation == kAudioServerPlugInIOOperationReadInput;
    if (inPlace != NULL) *inPlace = true;
    return noErr;
}

static OSStatus BeginIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client,
    UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo* cycle)
{
    return device == kDevice ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus DoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, AudioObjectID stream,
    UInt32 client, UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo* cycle, void* main, void* secondary)
{
    if (device != kDevice || stream != kStream) return kAudioHardwareBadObjectError;
    if (operation == kAudioServerPlugInIOOperationReadInput && main != NULL) {
        ReadRing((SInt64)llround(cycle->mInputTime.mSampleTime), frames, main);
    }
    return noErr;
}

static OSStatus EndIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client,
    UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo* cycle)
{
    return device == kDevice ? noErr : kAudioHardwareBadObjectError;
}

// MARK: 読み込み

static OSStatus Initialize(AudioServerPlugInDriverRef driver, AudioServerPlugInHostRef host)
{
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    gTicksPerFrame = 1e9 * base.denom / base.numer / kRate;
    return noErr;
}

static OSStatus CreateDevice(AudioServerPlugInDriverRef driver, CFDictionaryRef description,
    const AudioServerPlugInClientInfo* client, AudioObjectID* device)
{
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus DestroyDevice(AudioServerPlugInDriverRef driver, AudioObjectID device)
{
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus ChangeClient(
    AudioServerPlugInDriverRef driver, AudioObjectID device, const AudioServerPlugInClientInfo* client)
{
    return device == kDevice ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus ChangeConfiguration(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt64 action, void* info)
{
    return device == kDevice ? noErr : kAudioHardwareBadObjectError;
}

static HRESULT QueryInterface(void* driver, REFIID uuid, LPVOID* interface);
// このプロセスが終わるまで 1 つだけを使い続けるので、数を数えない
static ULONG AddRef(void* driver) { return 1; }
static ULONG Release(void* driver) { return 1; }

static AudioServerPlugInDriverInterface gInterface = {
    .QueryInterface = QueryInterface,
    .AddRef = AddRef,
    .Release = Release,
    .Initialize = Initialize,
    .CreateDevice = CreateDevice,
    .DestroyDevice = DestroyDevice,
    .AddDeviceClient = ChangeClient,
    .RemoveDeviceClient = ChangeClient,
    .PerformDeviceConfigurationChange = ChangeConfiguration,
    .AbortDeviceConfigurationChange = ChangeConfiguration,
    .HasProperty = HasProperty,
    .IsPropertySettable = IsPropertySettable,
    .GetPropertyDataSize = GetPropertyDataSize,
    .GetPropertyData = GetPropertyData,
    .SetPropertyData = SetPropertyData,
    .StartIO = StartIO,
    .StopIO = StopIO,
    .GetZeroTimeStamp = GetZeroTimeStamp,
    .WillDoIOOperation = WillDoIOOperation,
    .BeginIOOperation = BeginIOOperation,
    .DoIOOperation = DoIOOperation,
    .EndIOOperation = EndIOOperation,
};
static AudioServerPlugInDriverInterface* gInterfacePointer = &gInterface;

static HRESULT QueryInterface(void* driver, REFIID uuid, LPVOID* interface)
{
    if (interface == NULL) return E_POINTER;
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, uuid);
    Boolean known = CFEqual(requested, IUnknownUUID) || CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(requested);
    *interface = known ? &gInterfacePointer : NULL;
    return known ? S_OK : E_NOINTERFACE;
}

/// Info.plist の CFPlugInFactories に書いた入口
__attribute__((visibility("default"))) void* IrohaMicCreate(CFAllocatorRef allocator, CFUUIDRef type)
{
    return CFEqual(type, kAudioServerPlugInTypeUUID) ? &gInterfacePointer : NULL;
}
