import socket from '@ohos.net.socket';
import util from '@ohos.util';
import promptAction from '@ohos.promptAction';
import common from '@ohos.app.ability.common';
import fs from '@ohos.file.fs'; // 🔥 引入文件系统
import { BusinessError } from '@ohos.base';
import { audioManager } from '../utils/AudioManager';

enum MessageType {
  USER_TEXT = 'user_text',
  USER_VOICE = 'user_voice',
  BOT = 'bot'
}

class ChatMessage {
  id: string;
  type: MessageType;
  text: string;
  streaming: boolean;
  voiceDuration?: number;

  constructor(text: string, type: MessageType, streaming: boolean = false, duration: number = 0) {
    this.id = `${new Date().getTime()}_${Math.floor(Math.random() * 10000)}`;
    this.text = text;
    this.type = type;
    this.streaming = streaming;
    this.voiceDuration = duration;
  }
}

@Entry
@Component
struct Index {
  // =============================================================
  // ⚠️ 服务器配置
  private serverIp: string = '10.98.68.76'; // 请修改为您的实际 IP
  private serverPort: number = 8765;
  // =============================================================

  @State messages: Array<ChatMessage> = [];
  @State isConnected: boolean = false;
  @State statusText: string = "等待连接...";
  @State inputText: string = "";
  @State isVoiceMode: boolean = false;

  @State isRecording: boolean = false;
  @State isCanceling: boolean = false;
  private startY: number = 0;
  private recordStartTime: number = 0;

  private currentVoiceMsgId: string = "";
  private botFinishTimer: number = -1;

  private textDecoder: util.TextDecoder | null = null;
  scroller: Scroller = new Scroller();
  private tcpSocket: socket.TCPSocket | null = null;
  private heartbeatTimer: number = -1;
  private reconnectTimer: number = -1;
  private recvBuffer: Uint8Array = new Uint8Array(0);

  // 🔥 音频数据缓存
  private pcmDataParts: Uint8Array[] = [];
  private totalPcmLength: number = 0;

  aboutToAppear() {
    this.appendMessage(MessageType.BOT, "👋 你好！我是你的端侧智能助手。", false);

    let context = getContext(this) as common.UIAbilityContext;
    audioManager.init(context);

    this.textDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
    this.connectServer();
  }

  aboutToDisappear() {
    this.stopHeartbeat();
    audioManager.stopPlayback();
    if (this.reconnectTimer !== -1) clearTimeout(this.reconnectTimer);
    if (this.tcpSocket) {
      try { this.tcpSocket.close(); } catch (e) {}
    }
  }

  // =============================================================
  // 💾 新增：保存 WAV 文件的逻辑 (已修改为合并保存)
  // =============================================================

  // 🛠️ 辅助函数：将分段的 PCM 数据合并成一个完整的 Uint8Array
  mergePcmData(): Uint8Array {
    // 1. 创建一个总长度的容器
    let mergedData = new Uint8Array(this.totalPcmLength);
    let offset = 0;

    // 2. 依次拷贝每一段数据
    for (let part of this.pcmDataParts) {
      mergedData.set(part, offset);
      offset += part.length;
    }

    return mergedData;
  }

  saveWavFile() {
    if (this.totalPcmLength === 0) {
      promptAction.showToast({ message: '没有接收到音频数据' });
      return;
    }

    try {
      let context = getContext(this) as common.UIAbilityContext;
      // 使用时间戳防止文件名冲突
      let fileName = `tts_full_${new Date().getTime()}.wav`;
      let filePath = context.filesDir + '/' + fileName;

      // 打开文件
      let file = fs.openSync(filePath, fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);

      // 🔥 第一步：合并数据
      let fullPcmData = this.mergePcmData();

      // 🔥 第二步：构建 WAV 头 (注意使用合并后的真实长度)
      // 确保这里的 22050 与你服务端模型的采样率一致 (Huayan 模型通常是 22050)
      let header = this.buildWavHeader(fullPcmData.length, 22050, 1, 16);

      // 🔥 第三步：写入头 + 写入完整数据
      fs.writeSync(file.fd, header.buffer);
      fs.writeSync(file.fd, fullPcmData.buffer);

      fs.closeSync(file);

      console.info(`[AudioSaved] Path: ${filePath}, Size: ${fullPcmData.length + 44}`);
      promptAction.showDialog({
        title: '合并保存成功',
        message: `文件已生成:\n${fileName}\n大小: ${(fullPcmData.length / 1024).toFixed(2)} KB\n\n导出命令:\nhdc file recv ${filePath} D:\\`,
        buttons: [{ text: '确定', color: '#007DFF' }]
      });

      // 保存后清空缓存，准备下一次
      this.pcmDataParts = [];
      this.totalPcmLength = 0;

    } catch (e) {
      console.error(`Save file failed: ${JSON.stringify(e)}`);
      promptAction.showToast({ message: '保存失败' });
    }
  }

  // 构建标准 WAV 头的辅助函数
  buildWavHeader(totalDataLen: number, sampleRate: number, channels: number, bitDepth: number): Uint8Array {
    let byteRate = sampleRate * channels * bitDepth / 8;
    let blockAlign = channels * bitDepth / 8;
    let buffer = new ArrayBuffer(44);
    let view = new DataView(buffer);

    // RIFF chunk
    this.writeString(view, 0, 'RIFF');
    view.setUint32(4, 36 + totalDataLen, true); // File size - 8
    this.writeString(view, 8, 'WAVE');

    // fmt chunk
    this.writeString(view, 12, 'fmt ');
    view.setUint32(16, 16, true); // Subchunk1Size (16 for PCM)
    view.setUint16(20, 1, true);  // AudioFormat (1 for PCM)
    view.setUint16(22, channels, true);
    view.setUint32(24, sampleRate, true);
    view.setUint32(28, byteRate, true);
    view.setUint16(32, blockAlign, true);
    view.setUint16(34, bitDepth, true);

    // data chunk
    this.writeString(view, 36, 'data');
    view.setUint32(40, totalDataLen, true);

    return new Uint8Array(buffer);
  }

  writeString(view: DataView, offset: number, str: string) {
    for (let i = 0; i < str.length; i++) {
      view.setUint8(offset + i, str.charCodeAt(i));
    }
  }

  // =============================================================
  // 🎨 UI 构建
  // =============================================================
  @Builder MessageItem(msg: ChatMessage) {
    Row() {
      if (msg.type === MessageType.BOT) {
        Column() {
          Text() {
            Span(msg.text)
            if (msg.streaming) {
              Span(" ▋").fontColor('#007DFF').fontWeight(FontWeight.Bold).fontSize(18)
            }
          }
          .fontColor('#182431').fontSize(16).lineHeight(26)
        }
        .padding(12).backgroundColor('#FFFFFF').borderRadius(12)
        .shadow({ radius: 4, color: '#1a000000', offsetY: 2 })
        .constraintSize({ maxWidth: '80%' })
        .alignItems(HorizontalAlign.Start)
      } else {
        Column({ space: 6 }) {
          if (msg.type === MessageType.USER_VOICE) {
            Row() {
              Text("(((").fontSize(14).fontColor(Color.White).rotate({ angle: 180 }).margin({right: 5})
              Text(`${msg.voiceDuration}''`).fontSize(14).fontColor(Color.White)
            }
            .padding({ top: 8, bottom: 8, left: 14, right: 14 })
            .backgroundColor('#007DFF')
            .borderRadius(16)
            .justifyContent(FlexAlign.End)
            .width(60 + (msg.voiceDuration || 1) * 6)
            .alignSelf(ItemAlign.End)
          }
          if (msg.text && msg.text.length > 0) {
            Text(msg.text)
              .fontColor(Color.White)
              .fontSize(15)
              .lineHeight(22)
              .padding(10)
              .backgroundColor(msg.type === MessageType.USER_VOICE ? '#0066CC' : '#007DFF')
              .borderRadius(10)
              .alignSelf(ItemAlign.End)
          }
        }
        .alignItems(HorizontalAlign.End)
        .constraintSize({ maxWidth: '85%' })
      }
    }
    .width('100%').padding({ left: 15, right: 15, top: 8, bottom: 8 })
    .justifyContent(msg.type === MessageType.BOT ? FlexAlign.Start : FlexAlign.End)
  }

  build() {
    Stack({ alignContent: Alignment.Bottom }) {
      Column() {
        // 标题栏
        Row() {
          Column() {
            Text("RK3568 AI 助手").fontSize(18).fontWeight(FontWeight.Bold)
            Row() {
              Circle({ width: 8, height: 8 }).fill(this.isConnected ? '#00E096' : '#FFC107').margin({ right: 5 })
              Text(this.statusText).fontSize(12).fontColor('#999')
            }.margin({ top: 4 })
          }.alignItems(HorizontalAlign.Start)
          Blank()

          // 🔥 修改：增加保存音频按钮
          Button("💾 保存录音")
            .height(32).fontSize(12).backgroundColor('#E0E0E0').fontColor('#333')
            .margin({ right: 8 })
            .onClick(() => { this.saveWavFile(); })

          Button("测试音频")
            .height(32).fontSize(12).backgroundColor('#E0E0E0').fontColor('#333')
            .onClick(() => { this.sendTestAudio(); })
        }.width('100%').padding(15).backgroundColor('#F1F3F5')

        // 聊天列表
        List({ scroller: this.scroller }) {
          ForEach(this.messages, (msg: ChatMessage) => {
            ListItem() { this.MessageItem(msg) }
          }, (msg: ChatMessage) => `${msg.id}_${msg.text.length}_${msg.streaming}`)
        }
        .layoutWeight(1).backgroundColor('#F1F3F5').width('100%').padding({ bottom: 10 })

        // 底部输入区
        Row() {
          Button({ type: ButtonType.Circle }) {
            Text(this.isVoiceMode ? "⌨️" : "🎙️").fontSize(20)
          }
          .width(40).height(40).backgroundColor('#FFFFFF').fontColor('#333')
          .margin({ right: 10 })
          .onClick(() => { this.isVoiceMode = !this.isVoiceMode; })

          if (this.isVoiceMode) {
            Button(this.isCanceling ? "松开取消" : (this.isRecording ? "松开结束" : "按住说话"))
              .layoutWeight(1).height(40)
              .backgroundColor(this.isCanceling ? '#FF5252' : (this.isRecording ? '#CCCCCC' : '#FFFFFF'))
              .fontColor(this.isCanceling ? Color.White : '#333')
              .type(ButtonType.Normal).borderRadius(8)
              .onTouch((event: TouchEvent) => { this.handleVoiceTouch(event); })
          } else {
            TextInput({ text: this.inputText, placeholder: '发送消息...' })
              .layoutWeight(1).height(40).backgroundColor('#FFFFFF').borderRadius(8)
              .enterKeyType(EnterKeyType.Send)
              .onChange((value) => { this.inputText = value; })
              .onSubmit(() => this.sendTextMessage())
          }

          if (!this.isVoiceMode && this.inputText.length > 0) {
            Button("发送").height(32).backgroundColor('#007DFF').fontSize(14)
              .margin({ left: 10 }).onClick(() => this.sendTextMessage())
          }
        }
        .width('100%').padding(10).backgroundColor('#F9F9F9')
        .border({ width: { top: 1 }, color: '#EDEFEF' })
      }.width('100%').height('100%')

      if (this.isRecording) {
        Column() {
          Text(this.isCanceling ? "↩️" : "🎙️").fontSize(60).fontColor(Color.White).margin({ bottom: 10 })
          Text(this.isCanceling ? "松开手指 取消发送" : "手指上滑 取消发送")
            .fontColor(Color.White).fontSize(14)
        }
        .width(160).height(160).backgroundColor('rgba(0,0,0,0.7)').borderRadius(20)
        .justifyContent(FlexAlign.Center)
        .position({ x: '50%', y: '40%' }).translate({ x: '-50%' }).zIndex(999)
      }
    }
  }

  // =============================================================
  // 🧠 消息处理逻辑
  // =============================================================

  handleReceivedMessage(text: string) {
    if (text.startsWith("[ASR]:")) {
      let asrText = text.replace("[ASR]:", "").trim();
      this.updateVoiceMessage(asrText);
    }
    else if (text.startsWith("[DONE]:")) {
      let finalText = text.replace("[DONE]:", "").trim();
      this.updateVoiceMessage(finalText);
    }
    else if (text.startsWith("[USER]:")) {
      let userText = text.replace("[USER]:", "").trim();
      this.updateVoiceMessage(userText);
      this.currentVoiceMsgId = "";
    }
    else {
      if (text.includes("ping")) return;

      let cleanText = text;
      let isEnd = false;

      if (text.includes("[END]")) {
        cleanText = text.replace("[END]", "");
        isEnd = true;
      }

      if (cleanText.length > 0) {
        this.updateBotStreaming(cleanText);
      }

      if (isEnd) {
        this.finishBotStreaming();
      }
    }
  }

  updateVoiceMessage(newText: string) {
    if (this.messages.length === 0) return;
    let index = -1;
    if (this.currentVoiceMsgId !== "") {
      index = this.messages.findIndex(m => m.id === this.currentVoiceMsgId);
    }
    if (index === -1) {
      for (let i = this.messages.length - 1; i >= 0; i--) {
        if (this.messages[i].type === MessageType.USER_VOICE) {
          index = i;
          break;
        }
      }
    }
    if (index !== -1) {
      let oldMsg = this.messages[index];
      if (oldMsg.text !== newText) {
        let newMsg = new ChatMessage(newText, MessageType.USER_VOICE, false, oldMsg.voiceDuration);
        newMsg.id = oldMsg.id;
        this.messages[index] = newMsg;
        this.messages = this.messages.slice();
        this.scrollToBottom();
      }
    }
  }

  updateBotStreaming(token: string) {
    if (this.botFinishTimer !== -1) clearTimeout(this.botFinishTimer);

    let lastIndex = this.messages.length - 1;
    let lastMsg = this.messages[lastIndex];

    if (this.messages.length === 0 || lastMsg.type !== MessageType.BOT || !lastMsg.streaming) {
      this.appendMessage(MessageType.BOT, token, true);
    } else {
      let newMsg = new ChatMessage(lastMsg.text + token, MessageType.BOT, true);
      newMsg.id = lastMsg.id;
      this.messages[lastIndex] = newMsg;
      this.messages = this.messages.slice();
      this.scrollToBottom();
    }

    this.botFinishTimer = setTimeout(() => {
      this.finishBotStreaming();
    }, 3000);
  }

  finishBotStreaming() {
    if (this.botFinishTimer !== -1) clearTimeout(this.botFinishTimer);
    let lastIndex = this.messages.length - 1;
    if (lastIndex >= 0) {
      let lastMsg = this.messages[lastIndex];
      if (lastMsg.type === MessageType.BOT && lastMsg.streaming) {
        let newMsg = new ChatMessage(lastMsg.text, MessageType.BOT, false);
        newMsg.id = lastMsg.id;
        this.messages[lastIndex] = newMsg;
        this.messages = this.messages.slice();
      }
    }
  }

  appendMessage(type: MessageType, text: string, streaming: boolean, duration: number = 0) {
    let msg = new ChatMessage(text, type, streaming, duration);
    this.messages.push(msg);
    this.messages = this.messages.slice();
    this.scrollToBottom();
    return msg.id;
  }

  scrollToBottom() {
    setTimeout(() => { this.scroller.scrollEdge(Edge.Bottom); }, 50);
  }

  // =============================================================
  // 📡 网络与 TTS 逻辑
  // =============================================================

  connectServer() {
    if (this.isConnected) return;
    if (this.reconnectTimer !== -1) { clearTimeout(this.reconnectTimer); this.reconnectTimer = -1; }
    this.statusText = "正在连接...";
    try {
      if (this.tcpSocket) this.tcpSocket.close();
      this.tcpSocket = socket.constructTCPSocketInstance();
      this.initTcpListeners();
      let netAddress: socket.NetAddress = { address: this.serverIp, port: this.serverPort, family: 1 } as socket.NetAddress;
      this.tcpSocket.connect({ address: netAddress, timeout: 6000 } as socket.TCPConnectOptions, (err: BusinessError) => {
        if (err) { this.statusText = "连接失败"; this.scheduleReconnect(); return; }
        this.isConnected = true; this.statusText = "已连接"; this.startHeartbeat();
      });
    } catch (e) { this.scheduleReconnect(); }
  }

  scheduleReconnect() {
    this.isConnected = false; this.statusText = "断开，重连中...";
    this.stopHeartbeat();
    if (this.reconnectTimer === -1) {
      this.reconnectTimer = setTimeout(() => { this.reconnectTimer = -1; this.connectServer(); }, 3000);
    }
  }

  initTcpListeners() {
    if (!this.tcpSocket) return;
    this.tcpSocket.on('message', (value: socket.SocketMessageInfo) => {
      let buffer = value.message as ArrayBuffer;
      let newPart = new Uint8Array(buffer);
      // 简单的缓冲拼接
      let temp = new Uint8Array(this.recvBuffer.length + newPart.length);
      temp.set(this.recvBuffer, 0); temp.set(newPart, this.recvBuffer.length);
      this.recvBuffer = temp;

      while (this.recvBuffer.length >= 5) {
        let view = new DataView(this.recvBuffer.buffer, this.recvBuffer.byteOffset, this.recvBuffer.byteLength);
        let msgType = view.getUint8(0);
        let bodyLen = view.getUint32(1);
        let packetLen = 1 + 4 + bodyLen;

        if (this.recvBuffer.length < packetLen) break;

        let payload = this.recvBuffer.subarray(5, packetLen);

        // --- 0x01: 文本消息 ---
        if (msgType === 0x01) {
          try {
            let text = this.textDecoder?.decode(payload) || "";
            this.handleReceivedMessage(text);
          } catch (e) {}
        }
        // --- 0x03: TTS 音频数据 ---
        else if (msgType === 0x03) {
          // 1. 拷贝数据
          let audioChunk = payload.slice(0); // Uint8Array
          let chunkBuffer = audioChunk.buffer as ArrayBuffer;

          // 2. 尝试播放 (如果有硬件)
          audioManager.play(chunkBuffer);

          // 3. 🔥 保存到内存数组 (供模拟器保存文件)
          // 每次对话开始前，你可能需要手动点保存来清空之前的，或者
          // 如果 this.totalPcmLength 很大，说明积攒了很多
          this.pcmDataParts.push(audioChunk);
          this.totalPcmLength += audioChunk.length;
        }

        this.recvBuffer = this.recvBuffer.slice(packetLen);
      }
    });
    this.tcpSocket.on('close', () => this.scheduleReconnect());
    this.tcpSocket.on('error', () => this.scheduleReconnect());
  }

  sendPacket(type: number, data: string | ArrayBuffer) {
    if (!this.isConnected || !this.tcpSocket) return;
    let contentBytes: Uint8Array;
    if (typeof data === 'string') { contentBytes = new util.TextEncoder().encodeInto(data); } else { contentBytes = new Uint8Array(data); }
    let totalLen = 1 + 4 + contentBytes.length;
    let packet = new Uint8Array(totalLen);
    let view = new DataView(packet.buffer);
    view.setUint8(0, type); view.setUint32(1, contentBytes.length); packet.set(contentBytes, 5);
    this.tcpSocket.send({ data: packet.buffer as ArrayBuffer }).catch(() => {});
  }

  sendTextMessage() {
    if (!this.isConnected) { promptAction.showToast({ message: '请先连接' }); return; }
    if (this.inputText.trim() === "") return;

    // [提示] 如果你想把多次对话的录音累加到同一个文件里，注释掉下面两行
    this.pcmDataParts = [];
    this.totalPcmLength = 0;

    audioManager.stopPlayback();

    this.appendMessage(MessageType.USER_TEXT, this.inputText, false);
    this.sendPacket(0x01, this.inputText);
    this.inputText = "";
    this.finishBotStreaming();
  }

  handleVoiceTouch(event: TouchEvent) {
    if (!this.isConnected) return;
    if (event.type === TouchType.Down) {
      audioManager.stopPlayback();

      // [提示] 如果你想把多次对话的录音累加到同一个文件里，注释掉下面两行
      this.pcmDataParts = [];
      this.totalPcmLength = 0;

      this.isRecording = true; this.isCanceling = false;
      this.startY = event.touches[0].screenY;
      this.recordStartTime = new Date().getTime();
      this.finishBotStreaming();

      this.currentVoiceMsgId = this.appendMessage(MessageType.USER_VOICE, "正在识别...", false, 0);

      audioManager.startRecording((buffer: ArrayBuffer) => {
        if (this.isConnected && !this.isCanceling) { this.sendPacket(0x02, buffer); }
      });
    }
    else if (event.type === TouchType.Move) {
      let currentY = event.touches[0].screenY;
      this.isCanceling = (this.startY - currentY > 50);
    }
    else if (event.type === TouchType.Up) {
      audioManager.stopRecording();
      this.isRecording = false;
      if (!this.isCanceling) {
        this.sendPacket(0x01, "[VOICE_END]");
        let duration = Math.ceil((new Date().getTime() - this.recordStartTime) / 1000);
        if (duration < 1) duration = 1;

        let index = this.messages.findIndex(m => m.id === this.currentVoiceMsgId);
        if (index !== -1) {
          let oldMsg = this.messages[index];
          let newMsg = new ChatMessage(oldMsg.text, MessageType.USER_VOICE, false, duration);
          newMsg.id = oldMsg.id;
          this.messages[index] = newMsg;
          this.messages = this.messages.slice();
        }
      } else {
        let index = this.messages.findIndex(m => m.id === this.currentVoiceMsgId);
        if (index !== -1) {
          this.messages.splice(index, 1);
          this.messages = this.messages.slice();
        }
        promptAction.showToast({ message: '已取消' });
      }
      this.isCanceling = false;
    }
  }

  async sendTestAudio() {
    if (!this.isConnected) { promptAction.showToast({ message: '请先连接服务器' }); return; }
    try {
      // 清空音频缓存
      this.pcmDataParts = [];
      this.totalPcmLength = 0;

      let context = getContext(this) as common.UIAbilityContext;
      let fileData = await context.resourceManager.getRawFileContent("test_16k.wav");
      let duration = Math.ceil(fileData.byteLength / 32000);
      if (duration < 1) duration = 1;

      this.finishBotStreaming();
      this.currentVoiceMsgId = this.appendMessage(MessageType.USER_VOICE, "正在识别(测试)...", false, duration);

      let pcmData = fileData.byteLength > 44 ? fileData.slice(44) : fileData;
      const CHUNK_SIZE = 4096;
      let offset = 0;

      while (offset < pcmData.length) {
        let end = Math.min(offset + CHUNK_SIZE, pcmData.length);
        let chunk = pcmData.subarray(offset, end);
        this.sendPacket(0x02, chunk.buffer.slice(chunk.byteOffset, chunk.byteOffset + chunk.byteLength));
        offset = end;
        await new Promise<void>(resolve => setTimeout(resolve, 10));
      }
      this.sendPacket(0x01, "[VOICE_END]");
      promptAction.showToast({ message: '测试音频已发送' });
    } catch (e) {
      promptAction.showToast({ message: '测试失败: 未找到 test_16k.wav' });
    }
  }

  startHeartbeat() {
    this.stopHeartbeat();
    this.heartbeatTimer = setInterval(() => { this.sendPacket(0x01, "ping"); }, 20000);
  }

  stopHeartbeat() {
    if (this.heartbeatTimer !== -1) { clearInterval(this.heartbeatTimer); this.heartbeatTimer = -1; }
  }
}