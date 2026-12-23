#include "file_drop.h"

#include <ole2.h>
#include <shellapi.h>
#include <wrl/client.h>
#include <wrl/implements.h>

#include <utility>

#include "utils.h"

namespace {

FORMATETC FilesFormat() {
  return {CF_HDROP, nullptr, DVASPECT_CONTENT, -1, TYMED_HGLOBAL};
}

class DropTarget
    : public Microsoft::WRL::RuntimeClass<
          Microsoft::WRL::RuntimeClassFlags<Microsoft::WRL::ClassicCom>,
          IDropTarget> {
 public:
  DropTarget(FileDrop::HoverHandler on_hover, FileDrop::DropHandler on_drop)
      : on_hover_(std::move(on_hover)), on_drop_(std::move(on_drop)) {}

  IFACEMETHODIMP DragEnter(IDataObject* data, DWORD, POINTL,
                           DWORD* effect) override {
    FORMATETC format = FilesFormat();
    accepts_ = data->QueryGetData(&format) == S_OK;
    if (accepts_) {
      on_hover_(true);
    }
    return DragOver(0, POINTL{}, effect);
  }

  IFACEMETHODIMP DragOver(DWORD, POINTL, DWORD* effect) override {
    // Never a move: the files stay where they are.
    *effect = accepts_ ? DROPEFFECT_COPY : DROPEFFECT_NONE;
    return S_OK;
  }

  IFACEMETHODIMP DragLeave() override {
    if (accepts_) {
      on_hover_(false);
    }
    return S_OK;
  }

  IFACEMETHODIMP Drop(IDataObject* data, DWORD, POINTL,
                      DWORD* effect) override {
    DragOver(0, POINTL{}, effect);
    DragLeave();
    FORMATETC format = FilesFormat();
    STGMEDIUM medium{};
    if (!accepts_ || FAILED(data->GetData(&format, &medium))) {
      return S_OK;
    }
    const HDROP drop = static_cast<HDROP>(medium.hGlobal);
    std::vector<std::string> paths;
    const UINT count = ::DragQueryFileW(drop, 0xFFFFFFFF, nullptr, 0);
    for (UINT i = 0; i < count; i++) {
      std::wstring path(::DragQueryFileW(drop, i, nullptr, 0) + 1, L'\0');
      ::DragQueryFileW(drop, i, path.data(), static_cast<UINT>(path.size()));
      paths.push_back(Utf8FromUtf16(path.c_str()));
    }
    ::ReleaseStgMedium(&medium);
    on_drop_(paths);
    return S_OK;
  }

 private:
  FileDrop::HoverHandler on_hover_;
  FileDrop::DropHandler on_drop_;
  bool accepts_ = false;
};

}  // namespace

FileDrop::FileDrop(HWND window, HoverHandler on_hover, DropHandler on_drop)
    : window_(window) {
  const auto target = Microsoft::WRL::Make<DropTarget>(std::move(on_hover),
                                                       std::move(on_drop));
  if (target) {
    ::RegisterDragDrop(window_, target.Get());
  }
}

FileDrop::~FileDrop() { ::RevokeDragDrop(window_); }
