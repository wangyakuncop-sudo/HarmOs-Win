// AlbumSaver —— 把 PC 推上来的 PNG 存成设备相册里的一张照片（2026-11-30 新增）。
//
// 为什么不能用最直接的那条路：
//   `photoAccessHelper.MediaAssetChangeRequest.createImageAssetRequest()` / `createAsset()`
//   都要求 `ohos.permission.WRITE_IMAGEVIDEO`，而该权限是 **system_basic + user_grant + ACL 使能**。
//   本项目签名是 debug（apl=normal / acls=[]），声明它直接装机失败（和 READ_PASTEBOARD 同款），
//   运行时也必然 -1。所以「静默写相册」在普通应用上物理上不存在。
//
// 官方给普通应用的替代只有两条：
//   1) 安全控件 SaveButton —— 必须由用户点在**我们自己的界面**上；
//   2) showAssetsCreationDialog —— 系统弹一个「保存」确认框，用户点一下，免权限。
//   两条都躲不开人工确认。这里选 2：它不要求我们先画界面（无窗口 ability 也能调），
//   而且确认框是系统出的，不依赖我们的 UI 是否在前台。
//
// 流程：
//   PC 推 PNG 到 18768 → 本模块先写进应用沙箱 cacheDir（showAssetsCreationDialog 的源
//   uri 必须是沙箱内文件）→ 弹系统确认框 → 用户点「保存」→ 拿到目标媒体 uri →
//   把沙箱文件内容写进去 → 删沙箱临时文件。
import { photoAccessHelper } from '@kit.MediaLibraryKit';
import { fileIo, fileUri } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { hilog } from '@kit.PerformanceAnalysisKit';

const DOMAIN: number = 0x0A01;
const TAG: string = 'HarmLinkAlbum';

/** 落盘后返回相册里的目标 uri（形如 file://media/Photo/...），失败直接抛。 */
export async function savePngToAlbum(ctx: common.UIAbilityContext, png: Uint8Array): Promise<string> {
  const name: string = `harmlink_${Date.now()}`;
  const sandboxPath: string = `${ctx.cacheDir}/${name}.png`;

  // ① 先落沙箱。showAssetsCreationDialog 的 srcFileUris 只接受应用沙箱内的 file uri，
  //    直接传 /data/local/tmp 之类的公共路径会被拒。
  const f: fileIo.File = fileIo.openSync(
    sandboxPath,
    fileIo.OpenMode.CREATE | fileIo.OpenMode.READ_WRITE | fileIo.OpenMode.TRUNC);
  try {
    // Uint8Array 的 buffer 可能带 byteOffset（TCP 分包复用时会出现），
    // 拷一份干净的 ArrayBuffer 再写，避免把整块大 buffer 都写进文件。
    const ab: ArrayBuffer = new ArrayBuffer(png.length);
    new Uint8Array(ab).set(png);
    fileIo.writeSync(f.fd, ab);
  } finally {
    fileIo.closeSync(f);
  }

  const srcUri: string = fileUri.getUriFromPath(sandboxPath);
  hilog.info(DOMAIN, TAG, `弹保存确认框 src=${srcUri} ${png.length}B`);

  // ② 系统确认框。注意 showAssetsCreationDialog 是 **PhotoAccessHelper 的实例方法**，
  //    不是 photoAccessHelper 模块的顶层函数（SDK 里它是 interface 内部声明）。
  //    第二个参数是 PhotoCreationConfig[]，必须与 srcFileUris 一一对应。
  //    用户不点就一直挂着，没有超时 —— 所以本 ability 会一直活着直到用户操作完。
  const helper: photoAccessHelper.PhotoAccessHelper = photoAccessHelper.getPhotoAccessHelper(ctx);
  const cfg: photoAccessHelper.PhotoCreationConfig = {
    title: name,
    fileNameExtension: 'png',
    photoType: photoAccessHelper.PhotoType.IMAGE
  };
  let dests: Array<string>;
  try {
    dests = await helper.showAssetsCreationDialog([srcUri], [cfg]);
  } catch (e) {
    const err: BusinessError = e as BusinessError;
    hilog.error(DOMAIN, TAG, `确认框调用失败 code=${err.code} msg=${err.message}`);
    cleanup(sandboxPath);
    throw new Error(`showAssetsCreationDialog failed: ${err.code} ${err.message}`);
  }

  if (dests.length === 0) {
    // 用户点了取消：不是错误，如实记一笔就行。
    hilog.info(DOMAIN, TAG, '用户取消了保存');
    cleanup(sandboxPath);
    throw new Error('cancelled');
  }

  const destUri: string = dests[0];

  // ③ 把内容写进相册目标 uri。确认框只负责「授权 + 建空壳」，内容要自己写。
  const src: fileIo.File = fileIo.openSync(sandboxPath, fileIo.OpenMode.READ_ONLY);
  try {
    const dest: fileIo.File = fileIo.openSync(destUri, fileIo.OpenMode.READ_WRITE);
    try {
      fileIo.copyFileSync(src.fd, dest.fd);
    } finally {
      fileIo.closeSync(dest);
    }
  } finally {
    fileIo.closeSync(src);
  }

  cleanup(sandboxPath);
  hilog.info(DOMAIN, TAG, `已存入相册 ${destUri}`);
  return destUri;
}

/** 沙箱临时文件删不掉不影响结果，只记日志，不往上抛。 */
function cleanup(path: string): void {
  try {
    fileIo.unlinkSync(path);
  } catch (e) {
    hilog.warn(DOMAIN, TAG, `删临时文件失败 ${path}`);
  }
}
