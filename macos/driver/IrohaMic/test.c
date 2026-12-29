// 仮想マイクの動きを、インストールせずに確かめる（scripts/build-mic-driver.sh --test）。
// macOS のオーディオの仕組みの代わりに、プラグインを読み込んで同じ順に呼ぶ

#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdio.h>
#include <unistd.h>

static int gFailures, gChecks;
#define CHECK(condition, ...) \
    do { \
        gChecks++; \
        if (!(condition)) { gFailures++; printf("失敗 %d 行: ", __LINE__); printf(__VA_ARGS__); printf("\n"); } \
    } while (0)

static AudioServerPlugInDriverRef gDriver;
static const AudioObjectID kDevice = 2, kStream = 3;
enum { kFrames = 480 };

static AudioObjectPropertyAddress Address(AudioObjectPropertySelector selector, AudioObjectPropertyScope scope)
{
    return (AudioObjectPropertyAddress) {selector, scope, kAudioObjectPropertyElementMain};
}

static UInt32 GetUInt32(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress address = Address(selector, scope);
    UInt32 value = 0xdeadbeef, size = 0;
    OSStatus status = (*gDriver)->GetPropertyData(gDriver, object, 0, &address, 0, NULL, sizeof value, &size, &value);
    CHECK(status == noErr && size == 4, "プロパティ %x を読めない（%d）", (unsigned)selector, (int)status);
    return value;
}

/// 決まった値の標本を送る。`first` から 1 ずつ増える
static OSStatus Feed(SInt16 first, int count, SInt64 lead)
{
    SInt16 samples[4800];
    for (int i = 0; i < count; i++) samples[i] = (SInt16)(first + i);
    CFDataRef data = CFDataCreate(NULL, (const UInt8*)samples, count * 2);
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberSInt64Type, &lead);
    const void* keys[] = {CFSTR("samples"), CFSTR("lead")};
    const void* values[] = {data, number};
    CFDictionaryRef value = CFDictionaryCreate(
        NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    AudioObjectPropertyAddress address = Address('iFed', kAudioObjectPropertyScopeGlobal);
    OSStatus status = (*gDriver)->SetPropertyData(gDriver, kDevice, 0, &address, 0, NULL, sizeof value, &value);
    CFRelease(value);
    CFRelease(number);
    CFRelease(data);
    return status;
}

static void Read(SInt64 at, float* out, UInt32 frames)
{
    AudioServerPlugInIOCycleInfo cycle = {.mInputTime.mSampleTime = (Float64)at};
    OSStatus status = (*gDriver)->DoIOOperation(
        gDriver, kDevice, kStream, 1, kAudioServerPlugInIOOperationReadInput, frames, &cycle, out, NULL);
    CHECK(status == noErr, "読み取りに失敗（%d）", (int)status);
}

/// いまの標本の位置
static SInt64 Now(void)
{
    Float64 sample = 0;
    UInt64 host = 0, seed = 0;
    (*gDriver)->GetZeroTimeStamp(gDriver, kDevice, 1, &sample, &host, &seed);
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    UInt64 now = mach_absolute_time();
    CHECK(host <= now, "時刻の目印が先の時刻になっている");
    return (SInt64)(sample + (Float64)(now - host) * base.numer / base.denom * 48000 / 1e9);
}

/// 0 でない最初の標本の位置（無ければ -1）
static SInt64 FirstSound(SInt64 from, SInt64 to)
{
    float buffer[kFrames];
    for (SInt64 at = from; at < to; at += kFrames) {
        Read(at, buffer, kFrames);
        for (int i = 0; i < kFrames; i++)
            if (buffer[i] != 0) return at + i;
    }
    return -1;
}

static void TestProperties(void)
{
    AudioObjectID objects[] = {1, kDevice, kStream};
    AudioObjectPropertySelector selectors[] = {'bcls', 'clas', 'stdv', 'ownd', 'lnam', 'lmak', 'uid ', 'muid', 'tran',
        'akin', 'clkd', 'livn', 'goin', 'dflt', 'sflt', 'ltnc', 'stm#', 'ctrl', 'saft', 'nsrt', 'nsr#', 'hidn', 'dch2',
        'srnd', 'ring', 'cust', 'iFed', 'sact', 'sdir', 'term', 'schn', 'sfmt', 'sfma', 'pft ', 'pfta', 'dev#', 'box#',
        'rsrc'};
    // 大きさの問い合わせと中身の大きさが合うこと、大きさより小さい場所に書き込まないこと
    int known = 0;
    for (int o = 0; o < 3; o++)
        for (size_t s = 0; s < sizeof selectors / sizeof *selectors; s++) {
            AudioObjectPropertyAddress address = Address(selectors[s], kAudioObjectPropertyScopeInput);
            if (!(*gDriver)->HasProperty(gDriver, objects[o], 0, &address)) continue;
            known++;
            UInt32 size = 0, got = 0;
            UInt8 buffer[256];
            memset(buffer, 0xAA, sizeof buffer);
            CHECK((*gDriver)->GetPropertyDataSize(gDriver, objects[o], 0, &address, 0, NULL, &size) == noErr, "大きさ");
            OSStatus status = (*gDriver)->GetPropertyData(gDriver, objects[o], 0, &address, 0, NULL, size, &got, buffer);
            CHECK(status == noErr && got == size, "%d の %x: 大きさ %u と中身 %u が違う", o + 1,
                (unsigned)selectors[s], (unsigned)size, (unsigned)got);
            CHECK(buffer[size] == 0xAA, "%x が大きさを超えて書いた", (unsigned)selectors[s]);
        }
    CHECK(known > 40, "読めるプロパティが少ない（%d）", known);

    CHECK(GetUInt32(kDevice, 'dflt', 'inpt') == 1, "入力の既定の装置に選べない");
    CHECK(GetUInt32(kDevice, 'dflt', 'outp') == 0, "出力の既定の装置に選べてしまう");
    AudioObjectPropertyAddress streams = Address('stm#', 'outp');
    UInt32 size = 1;
    (*gDriver)->GetPropertyDataSize(gDriver, kDevice, 0, &streams, 0, NULL, &size);
    CHECK(size == 0, "出力がある");

    CFStringRef uid = CFSTR("dev.iroha.device.mic");
    AudioObjectPropertyAddress translate = Address('uidd', 'glob');
    AudioObjectID found = 0;
    (*gDriver)->GetPropertyData(gDriver, 1, 0, &translate, sizeof uid, &uid, sizeof found, &size, &found);
    CHECK(found == kDevice, "名前から装置を引けない");

    // 声は読み出せない
    AudioObjectPropertyAddress feed = Address('iFed', 'glob');
    CFDataRef data = NULL;
    (*gDriver)->GetPropertyData(gDriver, kDevice, 0, &feed, 0, NULL, sizeof data, &size, &data);
    CHECK(data != NULL && CFDataGetLength(data) == 0, "書き込み専用のプロパティから中身が読める");
    if (data) CFRelease(data);
}

static void TestAudio(void)
{
    // 誰も録音していない間の音は捨てる
    CHECK(Feed(1000, 960, 2880) == noErr, "書き込めない");
    CHECK((*gDriver)->StartIO(gDriver, kDevice, 1) == noErr, "始められない");
    CHECK(GetUInt32(kDevice, 'goin', 'glob') == 1, "動いていることになっていない");
    CHECK(FirstSound(0, 48000) == -1, "録音の前に届いた音が聞こえる");

    // 続けて届いた 3 つが、すき間なく、指定した先の位置から並ぶ
    SInt64 now = Now();
    for (int i = 0; i < 3; i++) Feed((SInt16)(1000 + 960 * i), 960, 2880);
    SInt64 start = FirstSound(0, now + 48000);
    CHECK(start - now >= 2880 && start - now < 2880 + 480, "始まりの位置 %lld", (long long)(start - now));
    float buffer[2880];
    Read(start, buffer, 2880);
    int wrong = 0;
    for (int i = 0; i < 2880; i++) wrong += buffer[i] != (float)(1000 + i) / 32768;
    CHECK(wrong == 0, "続きの音が %d 標本違う", wrong);
    // 前後は無音
    Read(start - kFrames, buffer, kFrames);
    CHECK(buffer[0] == 0 && buffer[kFrames - 1] == 0, "始まりの前が無音でない");
    Read(start + 2880, buffer, kFrames);
    CHECK(buffer[0] == 0 && buffer[kFrames - 1] == 0, "終わりのあとが無音でない");

    // 間を空けて次の発話。間は無音で、前の音は残らない
    usleep(200000);
    now = Now();
    Feed(5000, 960, 2880);
    SInt64 second = FirstSound(start + 2880, now + 48000);
    CHECK(second - now >= 2880 && second - now < 2880 + 480, "次の発話の位置 %lld", (long long)(second - now));

    // 溜まりすぎたら捨てる（0.5 秒＋先の分を大きく超えない）
    for (int i = 0; i < 200; i++) Feed(100, 960, 2880);
    SInt64 last = -1;
    now = Now();
    for (SInt64 at = now; at < now + 131072; at += kFrames)
        if (FirstSound(at, at + kFrames) >= 0) last = at;
    CHECK(last - now < 24000 + 2880 + 960 + 480, "溜まった長さ %lld", (long long)(last - now));

    // 形の違う値は受けない
    CFStringRef wrongValue = CFSTR("x");
    AudioObjectPropertyAddress feed = Address('iFed', 'glob');
    CHECK((*gDriver)->SetPropertyData(gDriver, kDevice, 0, &feed, 0, NULL, 8, &wrongValue) != noErr, "違う形を受けた");

    // 止めると音は消え、次に始めたときに残っていない
    CHECK((*gDriver)->StopIO(gDriver, kDevice, 1) == noErr, "止められない");
    CHECK(GetUInt32(kDevice, 'goin', 'glob') == 0, "止まったことになっていない");
    (*gDriver)->StartIO(gDriver, kDevice, 1);
    CHECK(FirstSound(0, 131072) == -1, "前の録音の音が残っている");
    (*gDriver)->StopIO(gDriver, kDevice, 1);
}

int main(int argc, char** argv)
{
    if (argc < 2) return 2;
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8*)argv[1], (CFIndex)strlen(argv[1]), true);
    CFPlugInRef plugIn = CFPlugInCreate(NULL, url);
    CFArrayRef factories = plugIn ? CFPlugInFindFactoriesForPlugInTypeInPlugIn(kAudioServerPlugInTypeUUID, plugIn) : NULL;
    if (factories == NULL || CFArrayGetCount(factories) != 1) {
        printf("プラグインの入口が見つからない\n");
        return 1;
    }
    IUnknownVTbl** unknown =
        CFPlugInInstanceCreate(NULL, CFArrayGetValueAtIndex(factories, 0), kAudioServerPlugInTypeUUID);
    if (unknown == NULL) {
        printf("プラグインを作れない\n");
        return 1;
    }
    (*unknown)->QueryInterface(
        unknown, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), (LPVOID*)(void*)&gDriver);
    if (gDriver == NULL) {
        printf("オーディオ用の入口が無い\n");
        return 1;
    }
    (*gDriver)->Initialize(gDriver, (AudioServerPlugInHostRef)gDriver); // プラグインは相手を使わない
    TestProperties();
    TestAudio();
    printf("%d 件を確かめ、失敗 %d 件\n", gChecks, gFailures);
    return gFailures > 0;
}
