// 文件名：audio_session.h。功能：控制本进程的Windows共享音频会话。用途：独立调节左右声道并在退出时恢复原值。
#ifndef RUNNER_AUDIO_SESSION_H_
#define RUNNER_AUDIO_SESSION_H_

#include <windows.h>
#include <audiopolicy.h>
#include <mmdeviceapi.h>
#include <wrl/client.h>
#include <algorithm>
#include <utility>
#include <map>
#include <string>
#include <vector>

class AudioBalance {
  struct Session {
    Microsoft::WRL::ComPtr<IChannelAudioVolume> channels;
    std::vector<float> original;
  };
  std::map<std::wstring, Session> held_;

  // 仅接受播放器进程拥有的会话，避免改写其他程序或系统默认输出的音量。
  bool Adjust(IAudioSessionControl* control, int balance) {
    using Microsoft::WRL::ComPtr;
    ComPtr<IAudioSessionControl2> detail;
    DWORD owner = 0;
    AudioSessionState state{};
    if (FAILED(control->QueryInterface(IID_PPV_ARGS(&detail))) ||
        detail->GetProcessId(&owner) != S_OK || owner != GetCurrentProcessId() ||
        FAILED(detail->GetState(&state)) || state == AudioSessionStateExpired) return false;
    LPWSTR raw = nullptr;
    if (FAILED(detail->GetSessionInstanceIdentifier(&raw)) || !raw) return false;
    const std::wstring key(raw);
    CoTaskMemFree(raw);
    auto entry = held_.find(key);
    if (entry == held_.end()) {
      Session session;
      UINT count = 0;
      if (FAILED(control->QueryInterface(IID_PPV_ARGS(&session.channels))) ||
          FAILED(session.channels->GetChannelCount(&count)) || count < 2 || count > 32) return false;
      session.original.resize(count);
      if (FAILED(session.channels->GetAllVolumes(count, session.original.data()))) return false;
      entry = held_.emplace(key, std::move(session)).first;
    }
    // 从最初的音量计算衰减，反复推拉不会叠加。其余环绕声道保持原值。
    auto values = entry->second.original;
    values[0] *= 1.0f - std::max(0, balance) / 100.0f;
    values[1] *= 1.0f + std::min(0, balance) / 100.0f;
    return SUCCEEDED(entry->second.channels->SetAllVolumes(
        static_cast<UINT>(values.size()), values.data(), nullptr));
  }

 public:
  // 设备切换或滤镜重建可能产生新会话，每次按PID重新定位，不根据易重名的设备描述匹配。
  bool Apply(int balance) {
    if (balance == 0) {
      Reset();
      return true;
    }
    if (balance < -100 || balance > 100) return false;
    using Microsoft::WRL::ComPtr;
    ComPtr<IMMDeviceEnumerator> enumerator;
    ComPtr<IMMDeviceCollection> outputs;
    UINT count = 0;
    if (FAILED(CoCreateInstance(__uuidof(MMDeviceEnumerator), nullptr, CLSCTX_ALL,
                                IID_PPV_ARGS(&enumerator))) ||
        FAILED(enumerator->EnumAudioEndpoints(eRender, DEVICE_STATE_ACTIVE, &outputs)) ||
        FAILED(outputs->GetCount(&count))) return false;
    bool applied = false;
    for (UINT index = 0; index < count; ++index) {
      ComPtr<IMMDevice> output;
      ComPtr<IAudioSessionManager2> manager;
      ComPtr<IAudioSessionEnumerator> sessions;
      int total = 0;
      if (FAILED(outputs->Item(index, &output)) ||
          FAILED(output->Activate(__uuidof(IAudioSessionManager2), CLSCTX_ALL, nullptr,
                                  reinterpret_cast<void**>(manager.GetAddressOf()))) ||
          FAILED(manager->GetSessionEnumerator(&sessions)) ||
          FAILED(sessions->GetCount(&total))) continue;
      for (int position = 0; position < total; ++position) {
        ComPtr<IAudioSessionControl> control;
        if (SUCCEEDED(sessions->GetSession(position, &control)) && Adjust(control.Get(), balance))
          applied = true;
      }
    }
    return applied;
  }

  // 归中及关闭时还原修改前的会话电平，已拔出的设备由系统回收。
  void Reset() {
    for (const auto& entry : held_) {
      const auto& session = entry.second;
      session.channels->SetAllVolumes(static_cast<UINT>(session.original.size()),
                                      session.original.data(), nullptr);
    }
    held_.clear();
  }
};

#endif  // RUNNER_AUDIO_SESSION_H_
