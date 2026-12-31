#ifndef RUNNER_CLIPBOARD_WRITER_H_
#define RUNNER_CLIPBOARD_WRITER_H_

#include <flutter/binary_messenger.h>
#include <flutter/encodable_value.h>
#include <flutter/method_channel.h>
#include <flutter/standard_method_codec.h>

#include <windows.h>

#include <memory>
#include <string>
#include <vector>

// 把选中内容一次原子地写进系统剪贴板。
//
// 任何「先写一次、再补一次」的实现都会在两次清空之间留下一个空档，读取方
// 正好在空档读就是空内容；把数据交给 OLE 做延迟渲染（`OleSetClipboard` +
// `IDataObject`）更糟：读取方 `GetClipboardData` 要回调本进程的 UI 线程，而
// 复制那一刻编辑器正在重建，读不到就超时返回空。两者都表现为粘贴时灵时不灵。
//
// 这里在同一个 `OpenClipboard` / `EmptyClipboard` / `SetClipboardData` 序列里
// 直接放入真实的全局内存：纯文本、CF_HTML、`text/html` 与图片位图（PNG、
// image/png、CF_DIB、CF_DIBV5）同时就位，读取方立刻拿得到，不依赖本进程再被调度。
class ClipboardWriter {
 public:
  ClipboardWriter(flutter::BinaryMessenger* messenger, HWND owner);
  ~ClipboardWriter();

  ClipboardWriter(const ClipboardWriter&) = delete;
  ClipboardWriter& operator=(const ClipboardWriter&) = delete;

 private:
  void HandleMethodCall(
      const flutter::MethodCall<flutter::EncodableValue>& call,
      std::unique_ptr<flutter::MethodResult<flutter::EncodableValue>> result);

  // 写入纯文本、HTML 与可选位图（PNG / CF_DIB / CF_DIBV5）；返回是否成功。
  bool Write(const std::string& text, const std::string& html,
             const std::vector<uint8_t>& png,
             const std::vector<uint8_t>& dib,
             const std::vector<uint8_t>& dibv5);

  const HWND owner_;
  std::unique_ptr<flutter::MethodChannel<flutter::EncodableValue>> channel_;
};

#endif  // RUNNER_CLIPBOARD_WRITER_H_
