#include "../CSeven/Wire.h"
#include <sys/resource.h>
#include <sys/stat.h>
#include <unistd.h>
#include <algorithm>
#include <vector>
#include <../plzma_private.hpp>
#include <../CPP/Common/MyCom.h>
#include <../CPP/Common/UTFConvert.h>
#include <../CPP/Windows/PropVariant.h>
#include <../CPP/7zip/Archive/IArchive.h>
#include <../CPP/7zip/Archive/DllExports2.h>
#include <../CPP/7zip/IPassword.h>
using NWindows::NCOM::CPropVariant;

static int requestFile(uint32_t index, Action action = File);

// PLzmaSDK's Swift wrapper drops empty directories and does not expose link
// attributes. Use the bundled SDK interfaces with app-owned descriptors only.
static const GUID sevenID = {0x23170F69, 0x40C1, 0x278A, {0x10, 0, 0, 1, 0x10, 7, 0, 0}};

class Stream final : public IInStream, public IOutStream, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_4(IInStream, ISequentialInStream, IOutStream, ISequentialOutStream)
    int fd;
public:
    explicit Stream(int file) : fd(file) {}
    ~Stream() { close(fd); }

    STDMETHOD(Read)(void *data, UInt32 size, UInt32 *done) noexcept override {
        auto n = read(fd, data, size);
        if (n < 0) return E_FAIL;
        if (done) *done = (UInt32)n;
        return S_OK;
    }

    STDMETHOD(Write)(const void *data, UInt32 size, UInt32 *done) noexcept override {
        auto n = write(fd, data, size);
        if (n != size) return E_FAIL;
        if (done) *done = size;
        return S_OK;
    }

    STDMETHOD(Seek)(Int64 offset, UInt32 origin, UInt64 *position) noexcept override {
        auto result = lseek(fd, offset, origin);
        if (result < 0) return E_FAIL;
        if (position) *position = result;
        return S_OK;
    }

    STDMETHOD(SetSize)(UInt64 size) noexcept override {
        return ftruncate(fd, size) == 0 ? S_OK : E_FAIL;
    }
};

// Present the numbered files as a single seekable 7z stream. Only one volume
// descriptor stays open, even for archives with thousands of small parts.
class VolumeStream final : public IInStream, public CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_2(IInStream, ISequentialInStream)
    const std::vector<UInt64> ends;
    UInt64 cursor = 0;
    UInt32 current = UINT32_MAX;
    int fd = -1;

public:
    explicit VolumeStream(const std::vector<UInt64> &offsets) : ends(offsets) {}
    ~VolumeStream() { if (fd >= 0) close(fd); }

    STDMETHOD(Read)(void *data, UInt32 size, UInt32 *done) noexcept override {
        if (done) *done = 0;
        if (!size || cursor >= ends.back()) return S_OK;
        auto it = std::upper_bound(ends.begin(), ends.end(), cursor);
        UInt32 index = (UInt32)(it - ends.begin());
        if (current != index) {
            if (fd >= 0) close(fd);
            fd = requestFile(index, Volume);
            if (fd < 0) return E_FAIL;
            current = index;
        }
        UInt64 start = index ? ends[index - 1] : 0;
        auto length = std::min<UInt64>(size, *it - cursor);
        auto read = pread(fd, data, length, cursor - start);
        if (read <= 0) return E_FAIL;
        cursor += read;
        if (done) *done = (UInt32)read;
        return S_OK;
    }

    STDMETHOD(Seek)(Int64 offset, UInt32 origin, UInt64 *position) noexcept override {
        if (origin > SEEK_END) return E_INVALIDARG;
        UInt64 base = origin == SEEK_SET ? 0 : origin == SEEK_CUR ? cursor : ends.back();
        if (offset < -(Int64)base || offset > INT64_MAX - (Int64)base) return E_INVALIDARG;
        cursor = (Int64)base + offset;
        if (position) *position = cursor;
        return S_OK;
    }
};

struct SourceItem {
    UString path;
    UInt64 size;
    bool directory;
};

struct Seven final : IArchiveOpenCallback, IArchiveExtractCallback, IArchiveUpdateCallback,
                     ICryptoGetTextPassword, ICryptoGetTextPassword2, CMyUnknownImp {
    Z7_COM_UNKNOWN_IMP_5(IArchiveOpenCallback, IArchiveExtractCallback, IArchiveUpdateCallback,
                         ICryptoGetTextPassword, ICryptoGetTextPassword2)
public:
    CMyComPtr<IInArchive> reader;
    std::vector<SourceItem> sources;
    std::vector<UInt64> volumeEnds;
    UString_Wipe password;
    AString path;
    bool hidden = false;
    bool requested = false;
    UInt32 completed = 0;
    UInt32 count = 0;

    STDMETHOD(SetTotal)(UInt64) noexcept override { return S_OK; }
    STDMETHOD(SetTotal)(const UInt64 *, const UInt64 *) noexcept override { return S_OK; }
    STDMETHOD(SetCompleted)(const UInt64 *) noexcept override { return S_OK; }
    STDMETHOD(SetCompleted)(const UInt64 *, const UInt64 *) noexcept override { return S_OK; }

    STDMETHOD(CryptoGetTextPassword)(BSTR *value) noexcept override {
        hidden = true;
        return password.IsEmpty() ? E_ABORT : StringToBstr(password, value);
    }
    STDMETHOD(CryptoGetTextPassword2)(Int32 *defined, BSTR *value) noexcept override {
        *defined = !password.IsEmpty();
        return *defined ? StringToBstr(password, value) : S_OK;
    }

    STDMETHOD(GetUpdateItemInfo)(UInt32, Int32 *data, Int32 *props, UInt32 *index) noexcept override {
        if (data) *data = 1;
        if (props) *props = 1;
        if (index) *index = UINT32_MAX;
        return S_OK;
    }

    STDMETHOD(GetProperty)(UInt32 index, PROPID key, PROPVARIANT *value) noexcept override {
        if (index >= sources.size()) return E_FAIL;
        const auto &source = sources[index];
        try {
            CPropVariant prop;
            switch (key) {
                case kpidPath: prop = source.path; break;
                case kpidSize: prop = source.size; break;
                case kpidIsDir: prop = source.directory; break;
                case kpidIsAnti: prop = false; break;
            }
            return prop.Detach(value);
        } catch (...) { return E_FAIL; }
    }

    template<class T> HRESULT stream(UInt32 index, T **result) {
        int fd = requestFile(index);
        if (fd < 0) return E_FAIL;
        auto *s = new (std::nothrow) Stream(fd);
        if (!s) { close(fd); return E_OUTOFMEMORY; }
        *result = s;
        (*result)->AddRef();
        return S_OK;
    }

    STDMETHOD(GetStream)(UInt32 index, ISequentialInStream **result) noexcept override {
        *result = nullptr;
        if (index >= sources.size()) return E_FAIL;
        return sources[index].directory ? S_OK : stream(index, result);
    }

    STDMETHOD(GetStream)(UInt32 index, ISequentialOutStream **result, Int32 mode) noexcept override {
        *result = nullptr;
        if (index >= count) return E_ABORT;
        return mode == NArchive::NExtract::NAskMode::kExtract ? stream(index, result) : S_OK;
    }

    STDMETHOD(PrepareOperation)(Int32 mode) noexcept override {
        requested = mode != NArchive::NExtract::NAskMode::kSkip;
        return S_OK;
    }

    STDMETHOD(SetOperationResult)(Int32 result) noexcept override {
        if (result != 0) return E_FAIL;
        if (requested) completed++;
        return S_OK;
    }
};

Seven *sevenCreate(const char *password) try {
    // The public constructor registers codecs and initializes shared tables.
    auto out = plzma_out_stream_create_memory_stream();
    auto encoder = plzma_encoder_create(&out, plzma_file_type_7z, plzma_method_LZMA2, {});
    bool ready = encoder.object != nullptr;
    plzma_encoder_release(&encoder);
    plzma_out_stream_release(&out);
    if (!ready) return nullptr;
    auto *s = new Seven();
    CMyComPtr<IArchiveOpenCallback> owner = s;
    if (password) {
        AString_Wipe utf8;
        utf8.AddFrom(password, (unsigned)strlen(password));
        if (!ConvertUTF8ToUnicode(utf8, s->password) || s->password.IsEmpty()) return nullptr;
    }
    owner.Detach();
    return s;
} catch (...) { return nullptr; }

void sevenFree(Seven *s) {
    if (s->reader) s->reader->Close();
    static_cast<IArchiveOpenCallback *>(s)->Release();
}

bool sevenAdd(Seven *s, const char *path, uint64_t size, bool directory) try {
    SourceItem item;
    if (!ConvertUTF8ToUnicode(AString(path), item.path)) return false;
    item.size = size;
    item.directory = directory;
    s->sources.push_back(item);
    return true;
} catch (...) { return false; }

bool sevenWrite(Seven *s, int fd, bool hideNames) try {
    CMyComPtr<IOutArchive> writer;
    CMyComPtr<ISetProperties> settings;
    if (CreateObject(&sevenID, &IID_IOutArchive, (void **)&writer) != S_OK ||
        writer.QueryInterface(IID_ISetProperties, &settings) != S_OK) return false;
    const wchar_t *names[] = {L"0", L"x", L"he", L"mt", L"s"};
    CPropVariant values[] = {CPropVariant(L"LZMA2"), CPropVariant((UInt32)3),
                             CPropVariant(hideNames), CPropVariant((UInt32)1), CPropVariant(false)};
    if (settings->SetProperties(names, values, 5) != S_OK) return false;
    CMyComPtr<IOutStream> output = new Stream(dup(fd));
    return writer->UpdateItems(output, (UInt32)s->sources.size(), s) == S_OK;
} catch (...) { return false; }

bool sevenOpen(Seven *s, int fd) try {
    if (CreateObject(&sevenID, &IID_IInArchive, (void **)&s->reader) != S_OK) return false;
    CMyComPtr<IInStream> input;
    if (fd >= 0) input = new Stream(dup(fd));
    else if (!s->volumeEnds.empty()) input = new VolumeStream(s->volumeEnds);
    else return false;
    const UInt64 offset = 0;
    if (s->reader->Open(input, &offset, s) != S_OK) return false;
    CPropVariant errors;
    return s->reader->GetArchiveProperty(kpidErrorFlags, &errors) == S_OK &&
        (errors.vt == VT_EMPTY || (errors.vt == VT_UI4 && errors.ulVal == 0)) &&
        s->reader->GetNumberOfItems(&s->count) == S_OK;
} catch (...) { return false; }

bool sevenItem(Seven *s, uint32_t index, Packet *item) try {
    CPropVariant name, length, folder, locked, attributes, anti, checksum;
    auto get = [&](PROPID key, CPropVariant &value) {
        return s->reader->GetProperty(index, key, &value) == S_OK;
    };
    if (!get(kpidPath, name) || name.vt != VT_BSTR ||
        !get(kpidSize, length) || length.vt != VT_UI8 ||
        !get(kpidIsDir, folder) || folder.vt != VT_BOOL ||
        !get(kpidEncrypted, locked) || locked.vt != VT_BOOL ||
        !get(kpidIsAnti, anti) || (anti.vt == VT_BOOL && anti.boolVal) ||
        !get(kpidAttrib, attributes) || !get(kpidCRC, checksum)) return false;

    item->directory = folder.boolVal;
    item->encrypted = locked.boolVal;
    item->size = length.uhVal.QuadPart;
    if (item->size && checksum.vt != VT_UI4) return false;
    item->crc = checksum.vt == VT_UI4 ? checksum.ulVal : 0;
    if (!item->size && item->crc != 0) return false;
    if (attributes.vt == VT_UI4) {
        auto mode = (attributes.ulVal >> 16) & S_IFMT;
        if ((attributes.ulVal & 0x400) || (mode && mode != (item->directory ? S_IFDIR : S_IFREG))) return false;
    }
    ConvertUnicodeToUTF8(UString(name.bstrVal), s->path);
    return strlcpy(item->text, s->path.Ptr(), sizeof(item->text)) < sizeof(item->text);
} catch (...) { return false; }

bool sevenExtract(Seven *s, const uint32_t *indices, uint32_t count, bool extract) try {
    s->completed = 0;
    return s->reader->Extract(indices, count, !extract, s) == S_OK && s->completed == count;
} catch (...) { return false; }

static int requestFile(uint32_t index, Action action) {
    Packet packet = {};
    packet.action = action;
    packet.index = index;
    int fd = -1;
    if (!transmit(0, &packet, -1) || !receivePacket(0, &packet, &fd) || packet.action != action) return -1;
    return fd;
}

int main() {
    const rlimit noCore = {0, 0};
    const rlimit maxFile = {2ULL << 30, 2ULL << 30};
    if (setrlimit(RLIMIT_CORE, &noCore) || setrlimit(RLIMIT_FSIZE, &maxFile)) return 1;
    Packet command = {};
    int fd;
    if (!receivePacket(0, &command, &fd) || command.action != Start) return 1;
    Seven *s = sevenCreate(command.text[0] ? command.text : nullptr);
    memset_s(&command, sizeof(command), 0, sizeof(command));
    if (!s) return 1;
    Packet reply = {};
    reply.action = Result;
    reply.success = true;
    std::vector<uint32_t> indices;
    while (transmit(0, &reply, -1) && receivePacket(0, &command, &fd)) {
        reply = {};
        reply.action = Result;
        switch (command.action) {
            case Add:
                reply.success = sevenAdd(s, command.text, command.size, command.directory);
                break;
            case Write:
                reply.success = fd >= 0 && sevenWrite(s, fd, command.hidden);
                break;
            case AddVolume: {
                UInt64 previous = s->volumeEnds.empty() ? 0 : s->volumeEnds.back();
                if (!command.size || command.size > maxFile.rlim_cur - previous) return 1;
                s->volumeEnds.push_back(previous + command.size);
                reply.success = true;
                break;
            }
            case Open:
                reply.success = sevenOpen(s, fd);
                reply.hidden = s->hidden;
                reply.index = s->count;
                break;
            case Item:
                reply.success = sevenItem(s, command.index, &reply);
                break;
            case Select:
                if (command.index >= s->count) return 1;
                indices.push_back(command.index);
                reply.success = true;
                break;
            case Extract:
                reply.success = command.index == indices.size() &&
                    sevenExtract(s, indices.data(), command.index, command.success);
                break;
            default: return 1;
        }
        if (fd >= 0) close(fd);
    }
    sevenFree(s);
}
