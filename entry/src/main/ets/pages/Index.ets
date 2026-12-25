import { common, ConfigurationConstant } from '@kit.AbilityKit';
import { webview } from '@kit.ArkWeb';
import { window, mediaquery } from '@kit.ArkUI';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { util, url } from '@kit.ArkTS';
import { TerminalView } from './Terminal';
import { AgentTerminal, AgentTerminalCommand } from '../platform/AgentTerminal';
import { BrowserControl, BrowserView } from './Browser';
import { BrowserConsentControl, BrowserConsentView } from './BrowserConsent';
import { BrowserBridge, BrowserBridgeApproval, BrowserBridgeHost } from '../platform/BrowserBridge';
import { BrowserRelayReady } from '../platform/BrowserRelay';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { NativeRuntime } from '../platform/NativeRuntime';
import { BackgroundKeepAlive } from '../platform/BackgroundKeepAlive';
import { PluginGuard } from '../platform/PluginGuard';
import { IMMERSIVE_TOP_GAP, avoidAreaBottom, setSystemBarVisible, windowModeRevision } from '../platform/WindowMode';
import BuildProfile from 'BuildProfile';

// 页面里的终端入口把 location.hash 改成 #dshterm，原生轮询 controller.getUrl() 读取，
// 不依赖 javascriptProxy 注册，避免桥上偶发失效。

// ArkWeb 7.0（Chrome/144 内核）缺少 ES2026 的 Map/WeakMap.prototype.getOrInsert{,Computed}
// （Chrome 145）与 Math.sumPrecise（Chrome 147）。随包引擎带的 PDF.js 6 现代构建会在
// 渲染期（WorkerTransport#cacheSimpleMethod、CanvasPattern、字形度量与 XFA 布局）直接
// 触发 TypeError，导致侧栏预览 docx/pptx/PDF 空白（issue #20）。这里在文档起点按特征探测
// 补齐缺失内置方法；若主线程需要补丁，同时包装同源 Worker（含 blob: module Worker）以保证
// Worker realm 在入口脚本执行前先安装同一份 polyfill。Chrome 147+ 原生已支持时整体为 no-op。
const WEB_COMPAT_DOCUMENT_SCRIPT: string =
  "(function(){try{(function installCompat(g){'use strict';" +
  "if(!g||g.__dshWebCompatShim){return;}g.__dshWebCompatShim=true;" +
  "var Obj=g.Object,TypeErr=g.TypeError,RangeErr=g.RangeError,M=g.Map,WM=g.WeakMap," +
  "MathObj=g.Math,Sym=g.Symbol,Num=g.Number,J=g.JSON,Refl=g.Reflect,Prox=g.Proxy;" +
  "var def=function(obj,key,fn){Obj.defineProperty(obj,key,{value:fn,writable:true,enumerable:false,configurable:true});};" +
  "var needed=false;" +
  "var mp=M&&M.prototype;" +
  "if(mp){var mHas=mp.has,mGet=mp.get,mSet=mp.set;" +
  "if(typeof mHas==='function'&&typeof mGet==='function'&&typeof mSet==='function'){" +
  "if(typeof mp.getOrInsert!=='function'){needed=true;def(mp,'getOrInsert',function getOrInsert(key,value){if(mHas.call(this,key)){return mGet.call(this,key);}mSet.call(this,key,value);return value;});}" +
  "if(typeof mp.getOrInsertComputed!=='function'){needed=true;def(mp,'getOrInsertComputed',function getOrInsertComputed(key,callback){var has=mHas.call(this,key);if(typeof callback!=='function'){throw new TypeErr('callback is not a function');}if(has){return mGet.call(this,key);}var k=key===0?0:key;var val=callback(k);mSet.call(this,k,val);return val;});}" +
  "}}" +
  "var wmp=WM&&WM.prototype;" +
  "if(wmp){var wmHas=wmp.has,wmGet=wmp.get,wmSet=wmp.set;" +
  "if(typeof wmHas==='function'&&typeof wmGet==='function'&&typeof wmSet==='function'){" +
  "var weakKey=function(k){return(typeof k==='object'&&k!==null)||typeof k==='function'||(typeof k==='symbol'&&(!Sym||typeof Sym.keyFor!=='function'||Sym.keyFor(k)===undefined));};" +
  "if(typeof wmp.getOrInsert!=='function'){needed=true;def(wmp,'getOrInsert',function getOrInsert(key,value){if(wmHas.call(this,key)){return wmGet.call(this,key);}wmSet.call(this,key,value);return value;});}" +
  "if(typeof wmp.getOrInsertComputed!=='function'){needed=true;def(wmp,'getOrInsertComputed',function getOrInsertComputed(key,callback){var has=wmHas.call(this,key);if(!weakKey(key)){throw new TypeErr('Invalid value used as weak map key');}if(typeof callback!=='function'){throw new TypeErr('callback is not a function');}if(has){return wmGet.call(this,key);}var val=callback(key);wmSet.call(this,key,val);return val;});}" +
  "}}" +
  "if(MathObj&&typeof MathObj.sumPrecise!=='function'){needed=true;" +
  "var B=MathObj.pow(2,1023),HB=MathObj.pow(2,1022),abs=MathObj.abs,MINV=Num.MIN_VALUE;" +
  "var addTo=function(p,x,useOv,ovRef){if(useOv){if(x>=B){x-=B;ovRef[0]+=1;}else if(x<=-B){x+=B;ovRef[0]-=1;}}var i=0;for(var j=0;j<p.length;j++){var y=p[j];if(abs(x)<abs(y)){var t=x;x=y;y=t;}var hi=x+y;var lo=y-(hi-x);if(lo!==0){p[i++]=lo;}if(useOv){if(hi>=B){hi-=B;ovRef[0]+=1;}else if(hi<=-B){hi+=B;ovRef[0]-=1;}}x=hi;}p.length=i;if(x!==0){p.push(x);}};" +
  "var roundP=function(p){var n=p.length,hi=0;if(n>0){hi=p[--n];while(n>0){var x=hi,y=p[--n];hi=x+y;var lo=y-(hi-x);if(lo!==0){if(n>0&&((lo<0&&p[n-1]<0)||(lo>0&&p[n-1]>0))){var y2=lo*2,x2=hi+y2;if(y2===x2-hi){hi=x2;}}break;}}}return hi;};" +
  "def(MathObj,'sumPrecise',function sumPrecise(items){" +
  "if(items===null||items===undefined){throw new TypeErr('Cannot convert undefined or null to object');}" +
  "var state=0,count=0,ovRef=[0],partials=[];" +
  "for(var n of items){count+=1;if(count>=9007199254740992){throw new RangeErr('Too many items in Math.sumPrecise');}if(typeof n!=='number'){throw new TypeErr('Math.sumPrecise requires numbers');}if(state===4){continue;}if(n!==n){state=4;continue;}if(n===Infinity){state=state===3?4:2;continue;}if(n===-Infinity){state=state===2?4:3;continue;}if(state===2||state===3){continue;}if(n===0&&1/n<0){continue;}state=1;if(n!==0){addTo(partials,n,true,ovRef);}}" +
  "if(state===4){return NaN;}if(state===2){return Infinity;}if(state===3){return -Infinity;}if(state===0){return -0;}" +
  "if(partials.length>1){var old=partials;partials=[];for(var k=0;k<old.length;k++){addTo(partials,old[k],true,ovRef);}}" +
  "var ov=ovRef[0];" +
  "if(ov===1&&partials.length>0&&partials[partials.length-1]<0){ov=0;addTo(partials,HB,false,ovRef);addTo(partials,HB,false,ovRef);}" +
  "else if(ov===-1&&partials.length>0&&partials[partials.length-1]>0){ov=0;addTo(partials,-HB,false,ovRef);addTo(partials,-HB,false,ovRef);}" +
  "if(ov===0){var res=roundP(partials);return res===0?0:res;}" +
  "if(ov>=3){return Infinity;}if(ov<=-3){return -Infinity;}" +
  "var scaled=[];addTo(scaled,ov*(B*0.25),false,ovRef);" +
  "for(var m=0;m<partials.length;m++){var v=partials[m],sv=v*0.25;addTo(scaled,sv!==0?sv:(v>0?MINV:-MINV),false,ovRef);}" +
  "return roundP(scaled)*4;" +
  "});}" +
  "if(needed){try{" +
  "var NativeWorker=g.Worker,UrlCtor=g.URL,BlobCtor=g.Blob;" +
  "if(typeof NativeWorker==='function'&&UrlCtor&&typeof UrlCtor.createObjectURL==='function'&&typeof UrlCtor.revokeObjectURL==='function'&&typeof BlobCtor==='function'&&Prox&&Refl){" +
  "var origCreate=UrlCtor.createObjectURL,origRevoke=UrlCtor.revokeObjectURL;" +
  "var blobMap=new M(),cleanupMap=new WM(),polyfillUrl='';" +
  "var getPolyfillUrl=function(){if(!polyfillUrl){polyfillUrl=origCreate.call(UrlCtor,new BlobCtor(['('+installCompat.toString()+')(globalThis);'],{type:'text/javascript'}));}return polyfillUrl;};" +
  "def(UrlCtor,'createObjectURL',function createObjectURL(obj){var out=origCreate.apply(this,arguments);try{if(obj instanceof BlobCtor){var t=String(obj.type||'').toLowerCase();if(t===''||t.indexOf('javascript')>=0||t.indexOf('ecmascript')>=0){if(blobMap.size>=256){var oldest=blobMap.keys().next();if(!oldest.done){blobMap.delete(oldest.value);}}blobMap.set(out,obj);}}}catch(e){}return out;});" +
  "def(UrlCtor,'revokeObjectURL',function revokeObjectURL(u){try{blobMap.delete(String(u));}catch(e){}return origRevoke.apply(this,arguments);});" +
  "if(NativeWorker.prototype&&typeof NativeWorker.prototype.terminate==='function'){var origTerminate=NativeWorker.prototype.terminate;def(NativeWorker.prototype,'terminate',function terminate(){var clean=cleanupMap.get(this);if(clean){cleanupMap.delete(this);clean();}return origTerminate.apply(this,arguments);});}" +
  "g.Worker=new Prox(NativeWorker,{construct:function(target,args,newTarget){" +
  "if(!args||args.length===0){return Refl.construct(target,args,newTarget);}" +
  "var rawUrl=args[0],parsed;" +
  "try{var base=(g.document&&g.document.baseURI)||(g.location&&g.location.href)||'';parsed=base?new UrlCtor(String(rawUrl),base):new UrlCtor(String(rawUrl));}catch(e){return Refl.construct(target,args,newTarget);}" +
  "var proto=String(parsed.protocol||'').toLowerCase();" +
  "var locOrigin=(g.location&&g.location.origin)||'';" +
  "var sameOrigin=locOrigin!==''&&locOrigin!=='null'&&parsed.origin===locOrigin;" +
  "if((proto!=='http:'&&proto!=='https:'&&proto!=='blob:')||!sameOrigin){return Refl.construct(target,args,newTarget);}" +
  "var targetUrl=parsed.href,clonedUrl='';" +
  "if(proto==='blob:'){var srcBlob=blobMap.get(targetUrl);if(srcBlob){clonedUrl=origCreate.call(UrlCtor,srcBlob);targetUrl=clonedUrl;}}" +
  "var pUrl=getPolyfillUrl(),isModule=!!(args[1]&&args[1].type==='module');" +
  "var revokeLines='try{URL.revokeObjectURL(self.location.href);}catch(e){}'+(clonedUrl?'try{URL.revokeObjectURL('+J.stringify(clonedUrl)+');}catch(e){}':'');" +
  "var wrapperCode=isModule?'import '+J.stringify(pUrl)+';import '+J.stringify(targetUrl)+';'+revokeLines:'importScripts('+J.stringify(pUrl)+','+J.stringify(targetUrl)+');'+revokeLines;" +
  "var wrappedUrl=origCreate.call(UrlCtor,new BlobCtor([wrapperCode],{type:'text/javascript'}));" +
  "var cleaned=false,cleanup=function(){if(cleaned){return;}cleaned=true;try{origRevoke.call(UrlCtor,wrappedUrl);}catch(e){}if(clonedUrl){try{origRevoke.call(UrlCtor,clonedUrl);}catch(e){}}};" +
  "var nextArgs=[wrappedUrl];for(var ai=1;ai<args.length;ai++){nextArgs.push(args[ai]);}" +
  "var worker;try{worker=Refl.construct(target,nextArgs,newTarget);}catch(err){cleanup();throw err;}" +
  "cleanupMap.set(worker,cleanup);" +
  "if(typeof worker.addEventListener==='function'){var onDone=function(){cleanupMap.delete(worker);cleanup();};try{worker.addEventListener('message',onDone,{once:true});worker.addEventListener('error',onDone,{once:true});}catch(e){}}" +
  "return worker;" +
  "}});" +
  "}}catch(e){}}" +
  "})(typeof globalThis!=='undefined'?globalThis:window);}catch(e){}})();";
// __WEB_COMPAT_SHIM_END__

// 附件上传的默认通道是 blob: Worker（dsh-client-file-upload 的 workerTransport），
// ArkWeb 对「blob URL 建 Worker + 立刻 revokeObjectURL」这条链路不可靠，表现为
// 任何附件都停在上传失败。客户端 FileUploadRuntime 构造时会读 globalThis.__DSH_FILE_UPLOAD__，
// 存在就改用它的 fetch 钩子；这里在文档开始时注入，保证早于客户端 Cordis 启动。
// fetch 是同源请求，cookie 由内核自动携带；个别内核拒绝 Blob 请求体时退成 ArrayBuffer 重发一次。
const UPLOAD_DOCUMENT_SCRIPT: string =
  "(function(){try{" +
  "var post=function(input,init){" +
  "if(!init||typeof Blob!=='function'||!(init.body instanceof Blob)){return fetch(input,init);}" +
  "return fetch(input,init).catch(function(error){" +
  "if(init.signal&&init.signal.aborted){throw error;}" +
  "return init.body.arrayBuffer().then(function(buffer){" +
  "var retry={};for(var key in init){if(key!=='body'&&key!=='duplex'){retry[key]=init[key];}}" +
  "retry.body=buffer;return fetch(input,retry);});});};" +
  "window.__DSH_FILE_UPLOAD__={fetch:post};" +
  "}catch(e){}})();";

// ArkWeb 把自定义 scheme 当 opaque URL：new URL('dsh-resource://file/…').hostname
// 恒为空，而客户端 @deepseek-ai/dsh-client-resources 的 protocolOf() 正是用
// hostname 当协议键。于是资源记录一律被判成「没有 provider」，侧栏文件、聊天
// 文件链接、交付物预览统一显示「文件资源服务不可用」。这里在文档起点只给
// dsh-resource: 且原生 hostname 为空的 URL 补出 host；解析正常的引擎和其它
// scheme 保持原样（鸿蒙 ArkWeb 7.0.0.105 实测 hostname 为空）。
const RESOURCE_URL_DOCUMENT_SCRIPT: string =
  "(function(){try{" +
  "if(window.__dshResourceUrlShim){return;}window.__dshResourceUrlShim=true;" +
  "var U=window.URL;if(!U||!U.prototype){return;}" +
  "var desc=Object.getOwnPropertyDescriptor(U.prototype,'hostname');" +
  "if(!desc||typeof desc.get!=='function'){return;}" +
  "var nativeGet=desc.get;" +
  "var hostOf=function(href){" +
  "var m=/^dsh-resource:\\/\\/([^\\/?#]*)/i.exec(String(href||''));" +
  "if(!m){return '';}" +
  "var authority=m[1];var at=authority.lastIndexOf('@');if(at>=0){authority=authority.slice(at+1);}" +
  "var colon=authority.lastIndexOf(':');if(colon>=0){authority=authority.slice(0,colon);}" +
  "if(!/^[A-Za-z0-9._~!$&'()*+,;=%-]+$/.test(authority)){return '';}" +
  "return authority.toLowerCase();};" +
  "var patched=function(){var host=nativeGet.call(this);if(host!==''){return host;}" +
  "try{if(String(this.protocol).toLowerCase()==='dsh-resource:'){return hostOf(this.href);}}catch(e){}" +
  "return host;};" +
  "Object.defineProperty(U.prototype,'hostname',{configurable:true,enumerable:desc.enumerable,get:patched,set:desc.set});" +
  "}catch(e){}})();";
// __RESOURCE_URL_SHIM_END__

// 文档开始就装两颗桥：
//   1. 外链：查询用量/充值/账号信息都是 <a target="_blank">。ArkWeb 在
//      multiWindowAccess(false) 下拿不到新窗口处理器会把渲染进程挂住，表现就是
//      点一下整页白屏、返回也退不出去。这里在捕获阶段拦下所有 target=_blank
//      锚点：站外的交给系统浏览器，站内的就地导航，绝不让内核去开新窗口。
//   2. 下载：DSH 的「下载」是把文件读成 blob 再点一个 <a download> 锚点，ArkWeb
//      不会替页面保存 blob: 下载（没设置下载委托时就是静默失败）。这里在文档起点
//      接管所有 <a download>（含脚本直接 anchor.click()、会话导出、预览下载）：
//      把字节经 javaScriptProxy 分片交给 Index，壳层弹系统保存框写文件。
//      注意不要伪造 window.dshDesktop：引擎里多处用 `"dshDesktop" in globalThis`
//      判断桌面版（onboarding、分析、拖拽等），塞一个假对象会把 Web 版行为改坏。
const BRIDGE_DOCUMENT_SCRIPT: string =
  "(function(){try{" +
  // __DSH_NONCE__ 由 Index.bridgeDocumentScript() 换成每次启动的随机 UUID；
  // 终端/下载桥消息必须带这个 nonce，避免同源以外或子框架页面伪造。
  "var _n=__DSH_NONCE__;" +
  "if(window.top===window){try{Object.defineProperty(window,'__dshNonce',{value:_n,writable:false,enumerable:false,configurable:false});}catch(e){window.__dshNonce=_n;}}" +
  "if(window.__dshNativeBridge){return;}window.__dshNativeBridge=true;" +
  "var CH=262144;" +
  "var send=function(u){try{if(window.top!==window){return;}console.log('DSH_TERM:'+_n+':'+JSON.stringify({op:'openExternal',url:String(u)}));}catch(e){}};" +
  "var external=function(u){var s=String(u||'');if(!/^https?:/i.test(s)){return false;}send(s);return true;};" +
  "window.open=function(url){var s=String(url||'');var stub={closed:false,opener:null,focus:function(){},close:function(){stub.closed=true;},location:{replace:function(u){external(u);},assign:function(u){external(u);}}};try{Object.defineProperty(stub.location,'href',{get:function(){return s;},set:function(u){external(u);},configurable:true});}catch(e){}if(s&&s!=='about:blank'){external(s);}return stub;};" +
  "var nameOf=function(url,fallback){try{var n=decodeURIComponent(String(url).split('?')[0].split('#')[0].split('/').pop()||'');return n||fallback;}catch(e){return fallback;}};" +
  "var blank=function(a){if(!a||!a.getAttribute){return false;}var t=String(a.getAttribute('target')||'').toLowerCase();if(t!=='_blank'&&t!=='_new'){return false;}var u;try{u=new URL(a.href,document.baseURI);}catch(e){return false;}if(u.origin===location.origin){try{location.assign(u.href);}catch(e){}return true;}return external(u.href);};" +
  "var b64=function(blob){return new Promise(function(resolve,reject){try{var r=new FileReader();r.onload=function(){var s=String(r.result||'');resolve(s.slice(s.indexOf(',')+1));};r.onerror=function(){reject(new Error('read'));};r.readAsDataURL(blob);}catch(e){reject(e);}});};" +
  "var waits={};" +
  "window.__dshSaveDone=function(id,path){var cb=waits[id];if(cb){delete waits[id];cb(String(path||''));}};" +
  "var sendBlob=function(name,mime,data){return new Promise(function(resolve,reject){var go=function(left){if(!window.dshNative){if(left<=0){reject(new Error('bridge'));return;}setTimeout(function(){go(left-1);},100);return;}var total=Math.max(1,Math.ceil(data.length/CH));var id=_n+':d'+Date.now().toString(36)+Math.random().toString(36).slice(2);for(var i=0;i<total;i++){if(!window.dshNative.put(id,name,mime,total,i,data.slice(i*CH,(i+1)*CH))){reject(new Error('put'));return;}}var timer=setTimeout(function(){if(waits[id]){delete waits[id];resolve('');}},180000);waits[id]=function(p){clearTimeout(timer);resolve(p);};};go(20);});};" +
  "var saveUrl=function(url,name){return fetch(String(url),{referrerPolicy:'no-referrer'}).then(function(r){if(!r.ok){throw new Error('fetch');}return r.blob();}).then(function(blob){return b64(blob).then(function(data){return sendBlob(String(name||nameOf(url,'download')),blob.type||'',data);});});};" +
  "window.__dshSaveUrl=function(url,name){try{saveUrl(url,name).catch(function(){});}catch(e){}};" +
  "var download=function(a){if(!a||!a.hasAttribute||!a.hasAttribute('download')){return false;}var href=a.href;if(!href){return false;}if(href.indexOf('blob:')!==0&&!/^https?:/i.test(href)){return false;}try{saveUrl(href,a.getAttribute('download')||nameOf(href,'download')).catch(function(){});}catch(e){}return true;};" +
  "var proto=window.HTMLAnchorElement&&HTMLAnchorElement.prototype;" +
  "if(proto&&proto.click){var orig=proto.click;proto.click=function(){if(download(this)){return;}if(blank(this)){return;}return orig.apply(this,arguments);};}" +
  "document.addEventListener('click',function(e){try{var t=e.target;var a=t&&t.closest?t.closest('a[href]'):null;if(!a){return;}if(download(a)){e.preventDefault();e.stopPropagation();return;}if(blank(a)){e.preventDefault();e.stopPropagation();}}catch(err){}},true);" +
  "}catch(e){}})();";

// 下载桥配额（页面 → javaScriptProxy）。单分片 base64 文本 256 KiB、单任务
// 64 MiB、所有进行中任务累计 64 MiB、同时最多 8 个未完成任务；5 分钟内没凑齐的分片任务按超时清理。
const DOWNLOAD_CHUNK_LIMIT = 262144;
const DOWNLOAD_BYTES_LIMIT = 67108864;
const DOWNLOAD_TOTAL_BYTES_LIMIT = 67108864;
const DOWNLOAD_JOB_LIMIT = 8;
const DOWNLOAD_JOB_TIMEOUT = 300000;

// javaScriptProxy 的落点：页面分片送来的下载内容。ArkTS 侧只在分片齐了之后才弹
// 系统保存框，写盘与回包都在 Index 里完成。
class DownloadSink {
  putImpl: (id: string, name: string, mime: string, total: number, seq: number, chunk: string) => boolean =
    () => false;
  put(id: string, name: string, mime: string, total: number, seq: number, chunk: string): boolean {
    return this.putImpl(id, name, mime, total, seq, chunk);
  }
}

interface DownloadJob {
  name: string;
  mime: string;
  total: number;
  got: number;
  // 已收到的 base64 解码后字节数（重复分片会先扣掉旧值），用于总大小上限。
  bytes: number;
  createdAt: number;
  parts: string[];
  filled: boolean[];
}

@Observed
class ShellStage {
  owner: string;
  cwd: string;
  left: number = 0;
  top: number = 0;
  width: number = 0;
  height: number = 0;
  visible: boolean = false;
  started: boolean = false;

  constructor(owner: string, cwd: string) {
    this.owner = owner;
    this.cwd = cwd;
  }
}

// ForEach 保留同一 owner 的组件，ObjectLink 只更新该标签的布局和可见性。
@Component
struct ShellPane {
  @ObjectLink stage: ShellStage;
  @Prop offsetTop: number;
  @Prop shellHostVisible: boolean;
  runtime?: NativeRuntime;
  onClose: () => void = () => {};

  build() {
    if (this.stage.started) {
      TerminalView({
        runtime: this.runtime,
        inputId: this.stage.owner,
        stageLeft: this.stage.left,
        stageTop: this.stage.top + this.offsetTop,
        stageWidth: this.stage.width,
        stageHeight: this.stage.height,
        visible: this.shellHostVisible && this.stage.visible,
        workspaceCwd: this.stage.cwd,
        onClose: this.onClose
      })
    }
  }
}

// 界面就是官方 Web GUI：设备内跑 `dsh --profile web`，Web 组件加载它打印的
// http://127.0.0.1:<port>。这里只保留启动/等待/失败三种状态，不再自绘会话界面。
@Entry
@Component
struct Index {
  @State private url: string = '';
  // 宿主专有控制对象，不提供给网页或现有桥。
  private browserControl: BrowserControl = new BrowserControl();
  private browserConsent: BrowserConsentControl = new BrowserConsentControl();
  private browserBridge?: BrowserBridge;
  // 不可信的主 GUI 标签，不是会话认证凭据。
  @State private browserSessionId: string = '';
  private browserAgentEpoch: number = 0;
  private browserLaunchId: string = '';
  private browserLaunchSession: string = '';
  @State private browserHostForeground: boolean = true;
  @State private browserAgentMessage: string = '';
  @State private browserAgentConnected: boolean = false;
  // 已由 Agent 或用户实际使用过共享浏览器；关掉标签/切走/掉线都不清除，
  // 只有状态条“停止”才同时清除页面数据和这个状态。
  @State private browserInUse: boolean = false;
  @State private browserAllowIntranet: boolean = false;
  @State private browserAllowAllPrivate: boolean = false;
  private stopBrowserAgent(message: string): void {
    this.browserAgentEpoch++;
    this.browserLaunchId = '';
    this.browserLaunchSession = '';
    this.browserConsent.cancel();
    const bridge = this.browserBridge;
    this.browserBridge = undefined;
    try { bridge?.stop(); } catch (_error) {}
    this.browserAgentConnected = false;
    this.browserAgentMessage = message;
  }

  // 原生按钮或当前会话的工具请求可启动；凭据由 relay 私有发布，绝不交给网页。
  private startBrowserAgent(): boolean {
    this.stopBrowserAgent('');
    const runtime = this.runtime;
    if (!runtime || !this.browserSurfaceReady || !this.browserAvailable() || this.browserControl.currentGeneration() === null ||
      this.browserSessionId === '') { this.browserAgentMessage = '浏览器或当前会话不可用'; return false; }
    const epoch = ++this.browserAgentEpoch;
    const visibleSessionId = (): string | null => this.browserSessionId !== '' ? this.browserSessionId : null;
    const host: BrowserBridgeHost = {
      visibleSessionId: (): string | null => epoch === this.browserAgentEpoch && this.browserAvailable()
        ? visibleSessionId() : null,
      authorize: async (details: BrowserBridgeApproval): Promise<boolean> => {
        if (epoch !== this.browserAgentEpoch || !this.browserAvailable()) { return false; }
        // 后台没有可见的确认界面：手动预设失败关闭，绝不静默放行。自动预设
        // 不经过这里（Bridge 走 automatic 分支）。
        if (!this.browserHostForeground) {
          this.browserAgentMessage = '后台无法弹出确认；请回到应用后重试。';
          return false;
        }
        if (epoch === this.browserAgentEpoch) {
          this.browserAgentMessage = 'Agent 请求：' + details.operation + '，等待确认。';
        }
        const allowed = await this.browserConsent.request(details);
        if (allowed && epoch === this.browserAgentEpoch && this.browserAvailable()) {
          this.browserAgentMessage = '已允许：' + details.operation + '。';
        }
        return allowed && epoch === this.browserAgentEpoch && this.browserAvailable();
      },
      automaticApproved: (details: BrowserBridgeApproval): void => {
        // Only a notice; the decision was made by the session's live preset.
        if (epoch !== this.browserAgentEpoch) { return; }
        this.browserAgentMessage = '已按当前会话权限自动放行：' + details.operation + '。';
      },
      automaticConfirmed: (): void => {
        // 自动模式下导航结束即重新绑定，不再要求用户点“确认当前页面”。
        if (epoch !== this.browserAgentEpoch) { return; }
        this.browserAgentMessage = '已按当前会话权限自动确认页面。';
      },
      automaticConfirmationFailed: (): void => {
        if (epoch !== this.browserAgentEpoch) { return; }
        this.browserAgentMessage = '页面仍未完成加载；自动确认会继续低速重试，也可手动确认当前页面。';
      },
      deliverReady: async (ready: BrowserRelayReady): Promise<void> => {
        if (epoch !== this.browserAgentEpoch || !this.browserAvailable()) { throw new Error('Browser stopped'); }
        // relay 已发布凭据；这里只确认桥仍属于可见浏览器，不读取或写入凭据。
      },
      networkPolicy: () => {
        let localPort = 0;
        try { if (this.url !== '') { localPort = Number(new url.URL(this.url).port) || 0; } } catch (_error) {}
        return {
          allowIntranet: this.browserAllowIntranet,
          allowAllPrivate: this.browserAllowAllPrivate,
          blockedLocalPort: localPort
        };
      },
      onClosed: (): void => {
        if (epoch === this.browserAgentEpoch) {
          this.browserConsent.cancel();
          this.browserAgentEpoch++;
          this.browserBridge = undefined;
          this.browserAgentConnected = false;
          this.browserAgentMessage = '浏览器 Agent 已关闭或发生错误；授权已取消。';
        }
      }
    };
    try {
      const bridge = new BrowserBridge(runtime, this.browserControl, host);
      this.browserBridge = bridge;
      bridge.start();
      if (epoch === this.browserAgentEpoch) {
        this.browserAgentConnected = true;
        this.browserInUse = true;
        this.browserAgentMessage = '浏览器 Agent 已连接；受限模式下每次操作仍需确认。';
        return true;
      }
    } catch (_error) { this.stopBrowserAgent('浏览器 Agent 启动失败，授权已取消。'); }
    return false;
  }
  // 浏览器 Web 在应用启动时就挂载成隐藏实例：应用进入后台后 ArkUI 不会再
  // 为新挂载的组件做 attach，只有“启动时已在”的实例能在后台继续被 Agent
  // 使用。显隐仍由 browserBounds 控制，数据在 attach 时清理。
  @State private showBrowser: boolean = true;
  @State private browserLeft: number = 0;
  @State private browserTop: number = 0;
  @State private browserWidth: number = 0;
  @State private browserHeight: number = 0;
  @State private measuredWindowWidth: number = 0;
  @State private measuredWindowHeight: number = 0;
  private browserSurfaceReady: boolean = false;
  @State private browserVisible: boolean = false;
  @State private browserFloating: boolean = false;
  @State private browserStageId: string = '';
  private browserStageGeneration: number = 0;
  private browserStageSeq: number = 0;
  @State private stageWidth: number = 0;
  @State private stageHeight: number = 0;
  @State private shellStages: ShellStage[] = [];
  private agentChannels: Map<string, AgentTerminal> = new Map<string, AgentTerminal>();
  @State private agentKeys: string[] = [];
  @State private activeAgentKey: string = '';
  @State private agentLeft: number = 0;
  @State private agentTop: number = 0;
  @State private agentWidth: number = 0;
  @State private agentHeight: number = 0;
  @State private status: string = '正在准备原生运行时';
  @State private detail: string = '';
  @State private failed: string = '';
  @State private busy: boolean = false;
  // Web GUI 自己也是异步启动的：页面 onPageEnd 只代表静态资源加载完，
  // 此时工作区/会话还在恢复，输入框和右栏按钮都还没就绪。先由原生启动页
  // 盖住 Web，等首个会话真正挂载后再露出界面，避免用户点到半成品 UI。
  @State private webReady: boolean = false;
  // 只有真的在解包时才提示「首次启动正在解包」；普通冷启动不该看到这句。
  @State private unpacking: boolean = false;
  private bootTimer: number = -1;
  private readyTimer: number = -1;
  private absoluteTimer: number = -1;
  private runtime?: NativeRuntime;
  private guard?: PluginGuard;
  private keepAlive: BackgroundKeepAlive = new BackgroundKeepAlive();
  private context?: common.UIAbilityContext;
  // 下载：页面通过 javaScriptProxy 分片送来的内容，齐了之后弹系统保存框。
  private downloads: Map<string, DownloadJob> = new Map();
  private downloadTotalBytes: number = 0;
  private downloadSink: DownloadSink = new DownloadSink();
  // 终端/下载桥的每次启动随机 nonce：只认注入到本地页面里的消息与下载任务。
  // UUID v4 由安全随机数生成，第三方页面拿不到同一文档里的 window.__dshNonce。
  private bridgeNonce: string = util.generateRandomUUID(true);
  private downloadTimer: number = -1;
  // 最后一次成功采样页面状态的时刻。渲染进程被新窗口请求挂住时轮询会停，
  // onBackPress 不能再拿残留的浮层状态把返回吞掉（白屏退不出去）。
  private uiAliveAt: number = 0;
  private controller: webview.WebviewController = new webview.WebviewController();
  private barTimer: number = -1;
  private keepAliveTimer: number = -1;
  private uiTimer: number = -1;
  private bootPerfAt: number = 0;
  // 页面浮层状态（返回手势按优先级逐层关闭）：
  //   menu 菜单 / dialog 设置等对话框 / right 右侧栏 / nav 左侧抽屉 / hero 首页 / conv 会话
  private webMenu: boolean = false;
  private webDialog: boolean = false;
  private webRight: boolean = false;
  private webNav: boolean = false;
  @State private webOverlayOpen: boolean = false;
  private keepAliveOn: boolean = false;
  private keepAliveDesired: boolean = false;
  private keepAliveInFlight: boolean = false;
  private keepAliveDenied: boolean = false;
  private backFallbackTimer: number = -1;
  private darkModeQuery?: mediaquery.MediaQueryListener;
  private destroyed: boolean = false;
  private darkModeHandler = (event: mediaquery.MediaQueryResult): void => {
    if (this.destroyed) { return; }
    this.barDark = event.matches;
    this.applyBars(this.barDark, this.barDark ? '#101113' : '#F7F7F0');
  };
  @State private barDark: boolean = false;
  // 页面要给前摄挖孔 / 状态栏（top）和底部手势条（bottom）让出的高度（vp）。
  // 两种模式都保持全屏布局，所以上下都靠这两项留边；非沉浸式顶部等于状态栏
  // 高度，沉浸式顶部等于挖孔底边再加一点余量。
  @State private insetTop: number = 0;
  @State private insetBottom: number = 0;
  // 设置里的「显示系统状态栏与底部手势条」（harmony-native.json）。
  @State private systemBarsOn: boolean = false;
  private systemBarsApplied: boolean = false;
  // 安全模式隔离提示：Web GUI 已经起来时用浮层提示还剩多少个插件被停用。
  @State private quarantineCount: number = 0;
  @State private quarantineError: string = '';
  private autoRestoreScheduled: boolean = false;
  @State private barBg: string = '#F7F7F0';
  private appliedBarRevision: number = -1;

  aboutToAppear(): void {
    this.bootPerfAt = Date.now();
    if (BuildProfile.DEBUG) { console.info('[boot-perf] index.aboutToAppear +0ms'); }
    try { this.context = this.getUIContext().getHostContext() as common.UIAbilityContext; } catch (error) { /* 取不到上下文时延后处理 */ }
    this.downloadSink.putImpl = (id: string, name: string, mime: string, total: number, seq: number, chunk: string): boolean => {
      return this.onDownloadChunk(id, name, mime, total, seq, chunk);
    };
    // 分片任务可能永远凑不齐：定时把超时的任务从 Map 里删掉，避免占内存。
    if (this.downloadTimer < 0) {
      this.downloadTimer = setInterval(() => { this.cleanupDownloads(); }, 60000);
    }
    this.systemBarsOn = this.readShowSystemBarsEarly();
    this.followSystemBars();
    this.startUiWatch();
    this.boot();
  }

  // EntryAbility 启动时已按镜像文件设过窗口模式；Index 在 runtime 创建前也会
  // 走一次 applyBars()，这里先把开关读进来，避免顶部留白按默认的「沉浸式」
  // 算、开局跳一下。
  private readShowSystemBarsEarly(): boolean {
    try {
      const context = this.context;
      if (!context) { return false; }
      const file = context.filesDir + '/harness-home/harmony-native.json';
      if (!fs.accessSync(file)) { return false; }
      const parsed = JSON.parse(fs.readTextSync(file)) as Record<string, boolean>;
      return parsed.showSystemBars === true;
    } catch (error) { return false; }
  }

  private uiWatchRunning: boolean = false;
  private uiSampleInFlight: boolean = false;
  private readonly uiWatchScript: string =
    "(function(){try{" +
    "var vis=function(el){if(!el||el.hidden||el.getAttribute('aria-hidden')==='true'){return false;}" +
    "if(el.closest&&el.closest('[hidden],[inert],[aria-hidden=\"true\"]')){return false;}" +
    "var node=el;while(node&&node.nodeType===1){var cs=getComputedStyle(node);" +
    "if(cs.display==='none'||Number(cs.opacity)===0){return false;}" +
    "if(node===el&&(cs.visibility==='hidden'||cs.visibility==='collapse')){return false;}" +
    "node=node.parentElement;}" +
    "var r=el.getBoundingClientRect();return r.width>1&&r.height>1;};" +
    "var anyVis=function(sel,pred){var list=document.querySelectorAll(sel);" +
    "for(var i=0;i<list.length;i++){if(vis(list[i])&&(!pred||pred(list[i]))){return true;}}return false;};" +
    "var s=document.querySelector('[data-conversation-session]');" +
    "var ready=!!s&&(s.getAttribute('data-conversation-session')||'').length>0;" +
    "var boot=!!document.querySelector('[data-dsh-boot]');" +
    "var home=!boot&&!!document.querySelector('[data-composer-seat]');" +
    "var nav=anyVis('[role=dialog][aria-label=\"导航\"],[role=dialog][aria-label=\"Navigation\"]',function(el){return el.getAttribute('aria-modal')==='true';});" +
    "var dialog=anyVis('[role=dialog]:not([aria-label=\"导航\"]):not([aria-label=\"Navigation\"]),[role=alertdialog]',function(el){return el.getAttribute('role')==='alertdialog'||el.getAttribute('aria-modal')==='true';});" +
    "var menu=anyVis('[role=menu]');" +
    "var right=anyVis('[aria-label=\"收起右侧边栏\"],[aria-label=\"Collapse right sidebar\"]');" +
    "return JSON.stringify({nav:nav,dialog:dialog,menu:menu,right:right,ready:ready,home:home,session:s?s.getAttribute('data-conversation-session'):''});" +
    "}catch(e){return '{}';}})()";

  private sampleUiState(): void {
    if (this.url === '' || this.destroyed) { return; }
    this.pollBrowserLaunch();
    if (this.uiSampleInFlight) { return; }
    this.uiSampleInFlight = true;
    try {
      this.controller.runJavaScript(this.uiWatchScript).then((result: string) => {
        this.uiSampleInFlight = false;
        if (this.destroyed) { return; }
        try {
          this.uiAliveAt = Date.now();
          let text = String(result);
          if (text.startsWith('"')) { text = JSON.parse(text) as string; }
          const state = JSON.parse(text) as Record<string, Object>;
          const session = typeof state['session'] === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(state['session'] as string)
            ? state['session'] as string : '';
          if (session !== this.browserSessionId) {
            this.browserSessionId = session;
            this.browserLaunchId = '';
            this.browserLaunchSession = '';
            if (this.browserBridge) { this.stopBrowserAgent('当前会话已变化，浏览器 Agent 已停止。'); }
            this.browserControl.setVisible(this.browserAvailable());
          }
          if (state['ready'] === true) { this.markWebReady(); }
          else if (state['home'] === true) { this.armReadyFallback(); }
          this.webNav = state['nav'] === true;
          this.webDialog = state['dialog'] === true;
          this.webMenu = state['menu'] === true;
          this.webRight = state['right'] === true;
          this.webOverlayOpen = this.webMenu || this.webDialog || this.webNav;
        } catch (error) { /* 解析失败时保留上一次状态 */ }
      }).catch(() => { this.uiSampleInFlight = false; });
    } catch (error) {
      this.uiSampleInFlight = false;
      /* Web 未挂载 */
    }
  }

  // 返回手势需要同步判断页面上的浮层，runJavaScript 是异步的：就绪前每 120ms
  // 采样以尽快撤下启动遮罩，就绪后恢复每 500ms 采样。
  private startUiWatch(): void {
    if (this.uiWatchRunning) { return; }
    this.uiWatchRunning = true;
    const tick = (): void => {
      if (!this.uiWatchRunning) { return; }
      this.sampleUiState();
      const delay = this.url !== '' && !this.webReady ? 120 : 500;
      this.uiTimer = setTimeout(tick, delay);
    };
    this.uiTimer = setTimeout(tick, 500);
  }

  // Same-UID request carries only a session label; it never authorizes an
  // operation. The GUI must still show that session and the normal bridge
  // performs its per-operation page, session and approval checks.
  private pollBrowserLaunch(): void {
    try {
      if (!this.context) { return; }
      // 后台仍允许重连已经打开的浏览器实例：中继因页面状态失败关闭后，
      // 自动模式不应因为“应用在后台”就永远无法恢复。需要新开面板的路径
      // 在下面按前台单独拒绝。
      const dir = this.context.filesDir + '/browser-managed';
      if (!fs.accessSync(dir) || !fs.lstatSync(dir).isDirectory()) { return; }
      const entries: string[] = [];
      for (const name of fs.listFileSync(dir)) {
        if (/^launch-request-([a-f0-9]{32})\.json$/.test(name) || name === 'launch-request.json') {
          entries.push(name);
        }
      }
      // 优先尝试最新写入的请求，避免已超时或未匹配的旧文件饿死新请求。
      entries.sort((a: string, b: string) => {
        try { return fs.lstatSync(dir + '/' + b).mtime - fs.lstatSync(dir + '/' + a).mtime; }
        catch (_error) { return 0; }
      });
      for (const name of entries) {
        const match = /^launch-request-([a-f0-9]{32})\.json$/.exec(name);
        try {
          if (this.handleBrowserLaunch(dir + '/' + name, match ? match[1] : '')) { return; }
        } catch (_error) { /* request is incomplete or its owner removed it */ }
      }
    } catch (_error) { /* absent or untrusted directory */ }
  }

  private handleBrowserLaunch(file: string, expectedId: string): boolean {
    const stat = fs.lstatSync(file);
    if (stat.isSymbolicLink() || !stat.isFile() || stat.size > 1024) { return false; }
    const request = JSON.parse(fs.readTextSync(file)) as Record<string, Object>;
    const id = request['id'];
    const session = request['sessionId'];
    const deadline = Number(request['deadline']);
    const now = Date.now();
    if (request['version'] !== 1 || typeof id !== 'string' || !/^[a-f0-9]{32}$/.test(id) ||
      (expectedId !== '' && id !== expectedId) ||
      typeof session !== 'string' || !/^[A-Za-z0-9_-]{1,128}$/.test(session) ||
      !Number.isSafeInteger(deadline) || deadline > now + 20000) { return false; }
    if (deadline <= now) {
      if (expectedId !== '') { fs.unlinkSync(file); }
      return false;
    }
    // 会话由 GUI 同步；异会话请求不能占用本轮轮询，否则较新的请求会饿死当前会话。
    if (this.browserSessionId !== '' && session !== this.browserSessionId) { return false; }
    if (id !== this.browserLaunchId) {
      const script = '(function(){return typeof window.__dshOpenAgentBrowser === "function" && ' +
        'window.__dshOpenAgentBrowser(' + JSON.stringify(session) + ');})()';
      const result = this.controller.runJavaScript(script);
      this.browserLaunchId = id;
      this.browserLaunchSession = '';
      result.then((value: string) => {
        if (this.browserLaunchId !== id) { return; }
        // ArkWeb 可能把脚本结果作为带引号的 JSON 字符串返回；与页面状态
        // 轮询一样先解码，避免布尔 true 变成 "true" 导致 launch 永远失败。
        let opened = String(value);
        if (opened.startsWith('"')) {
          try { opened = JSON.parse(opened) as string; } catch (_error) { opened = ''; }
        }
        // __dshOpenAgentBrowser 返回 true 只说明请求来自当前可见会话，不改变
        // 任何侧栏或标签状态。没有别的会话占用浏览器时直接使用主界面下方的预挂载
        // 实例，用户需要查看时可主动打开「共享浏览器」看到同一个实例。
        const sessionAvailable = this.browserSessionId === '' || this.browserSessionId === session;
        if (opened === 'true' && Date.now() < deadline && fs.accessSync(file) && sessionAvailable) {
          if (this.browserSessionId === '') {
            this.browserSessionId = session;
            this.browserVisible = false;
          }
          this.browserLaunchSession = session;
          // 启动时已预挂载；这里再确认一次，后台也不卸载隐藏 Web。
          this.showBrowser = true;
          // 后台时 @Prop 的可见性通知可能来不及到达 BrowserView；直接标记
          // control 可用，让下一次轮询能启动中继。
          try { this.browserControl.setVisible(true); } catch (_error) {}
        } else { this.browserLaunchId = ''; }
      }).catch(() => { if (this.browserLaunchId === id) { this.browserLaunchId = ''; } });
      return true;
    }
    if (this.browserAvailable() && this.browserControl.currentGeneration() === null) {
      try { this.browserControl.setVisible(true); } catch (_error) {}
    }
    if (this.browserLaunchSession === session && this.browserSessionId === session &&
      this.browserSurfaceReady && this.stageWidth > 1 &&
      this.stageHeight > 1 && this.browserAvailable() &&
      this.browserControl.currentGeneration() !== null && !this.browserBridge && this.startBrowserAgent()) {
      this.browserLaunchSession = '';
    }
    return true;
  }

  private pressEscape(): void {
    try {
      this.controller.runJavaScript(
        "(function(){try{document.dispatchEvent(new KeyboardEvent('keydown',{key:'Escape',code:'Escape',bubbles:true}));" +
        "setTimeout(function(){try{if(document.activeElement)document.activeElement.blur();}catch(e){}},250);}catch(e){}})()"
      ).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }

  private clickSidebarToggle(): void {
    try {
      this.controller.runJavaScript(
        "(function(){try{var es=[].slice.call(document.querySelectorAll('[aria-label=\"打开侧边栏\"],[aria-label=\"Open sidebar\"]'));" +
        "for(var i=0;i<es.length;i++){if(es[i].getBoundingClientRect().x>=0){" +
        "es[i].click();es[i].blur();if(document.activeElement)document.activeElement.blur();return;}}}catch(e){}})()"
      ).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }

  // 菜单没有 Escape 处理，点它自己的触发按钮（aria-expanded=true）才会收起。
  private closeMenu(): void {
    try {
      this.controller.runJavaScript(
        "(function(){try{var es=[].slice.call(document.querySelectorAll('[aria-haspopup=menu][aria-expanded=true]'));" +
        "for(var i=0;i<es.length;i++){if(es[i].getBoundingClientRect().x>=0){" +
        "es[i].click();es[i].blur();if(document.activeElement)document.activeElement.blur();return;}}}catch(e){}})()"
      ).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }

  onPageShow(): void {
    this.browserHostForeground = true;
    if (this.downloadTimer < 0) {
      this.downloadTimer = setInterval(() => { this.cleanupDownloads(); }, 60000);
    }
    if (this.url !== '') {
      if (this.barTimer < 0) {
        this.barTimer = setInterval(() => { this.syncBarsFromPage(); this.syncInsets(); }, 2000);
      }
      if (this.keepAliveTimer < 0) {
        this.keepAliveTimer = setInterval(() => { this.syncUiFlags(); }, 3000);
      }
    }
    if (this.browserBridge) { this.browserAgentMessage = '已回到前台，浏览器 Agent 保持连接。'; }
  }
  // 切后台不再停桥：中继与浏览器实例保留，auto / danger-full-access 下后台
  // 操作与前台一致。需要人工确认的预设由 host.authorize 失败关闭（后台没有
  // 可见的确认界面，不能静默放行）。
  onPageHide(): void {
    this.browserHostForeground = false;
    if (this.barTimer >= 0) { clearInterval(this.barTimer); this.barTimer = -1; }
    if (this.keepAliveTimer >= 0) { clearInterval(this.keepAliveTimer); this.keepAliveTimer = -1; }
    if (this.downloadTimer >= 0) { clearInterval(this.downloadTimer); this.downloadTimer = -1; }
    // 不清 browserLaunchSession：后台首次唤起需要它在下一次轮询启动中继。
    if (this.browserBridge) {
      this.browserAgentMessage = '已进入后台，浏览器 Agent 保持连接；自动放行模式仍可操作。';
    }
  }

  aboutToDisappear(): void {
    this.destroyed = true;
    this.clearAgentTerminals();
    this.stopBrowserAgent('页面已销毁，浏览器 Agent 已停止。');
    this.browserConsent.destroy();
    if (this.barTimer >= 0) { clearInterval(this.barTimer); this.barTimer = -1; }
    if (this.readyTimer >= 0) { clearTimeout(this.readyTimer); this.readyTimer = -1; }
    if (this.absoluteTimer >= 0) { clearTimeout(this.absoluteTimer); this.absoluteTimer = -1; }
    if (this.keepAliveTimer >= 0) { clearInterval(this.keepAliveTimer); this.keepAliveTimer = -1; }
    this.uiWatchRunning = false;
    if (this.uiTimer >= 0) { clearTimeout(this.uiTimer); this.uiTimer = -1; }
    if (this.downloadTimer >= 0) { clearInterval(this.downloadTimer); this.downloadTimer = -1; }
    if (this.backFallbackTimer >= 0) { clearTimeout(this.backFallbackTimer); this.backFallbackTimer = -1; }
    if (this.darkModeQuery) {
      try { this.darkModeQuery.off('change', this.darkModeHandler); } catch (_error) {}
      this.darkModeQuery = undefined;
    }
    this.stopUnpackingWatch();
    this.runtime?.stopWebUI();
    const context = this.context;
    if (context) { this.keepAlive.stop(context); }
  }

  // 系统返回手势的语义：
  //  1. 终端浮层可见时先收起右侧栏，会话继续跑（只有 tab 的 × 才停止会话）；
  //  2. 其余情况交给 Web 自己返回（历史/路由），与浏览器的返回一致；
  //  3. Web 没有可回退的历史时再交回系统（退到后台/退出）。
  private collapseRightSidebar(): void {
    try {
      this.controller.runJavaScript(
        "(function(){try{if(window.__dshCollapseRightSidebar)window.__dshCollapseRightSidebar();}catch(e){}" +
        "var es=[].slice.call(document.querySelectorAll('[aria-label]'));" +
        "for(var i=0;i<es.length;i++){var a=es[i].getAttribute('aria-label')||'';" +
        "if(/^(collapse|收起)\\b.*(right sidebar|右侧边栏)$/i.test(a)){es[i].click();break;}}" +
        "setTimeout(function(){try{if(document.activeElement)document.activeElement.blur();}catch(e){}},250);" +
        "})()"
      ).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }

  onBackPress(): boolean {
    if (this.browserConsent.isPending()) {
      this.browserConsent.cancel();
      return true;
    }
    if (this.browserActuallyVisible() && !this.browserFloating) {
      // 返回手势只收起停靠侧栏：原生浏览器实例、页面和 Agent 会话都继续存活，重新
      // 展开侧栏就能接着用；浮动面板不归侧栏收起控制，交由页面常规返回处理。
      // 标签 × / 原生“关闭”只调用 closeBrowserTab；真正停止只走状态条。
      this.collapseRightSidebar();
      // 收起由页面异步完成。页面没响应（脚本报错、aria-label 失效）时不能把用户
      // 困在浮层里：下一拍仍然可见就关闭浏览器标签（不停止浏览器）。记录触发时的 stage、代数与会话，
      // 避免用户迅速重新展开、切换会话或切出浮层后被旧定时器误关。
      if (this.backFallbackTimer >= 0) { clearTimeout(this.backFallbackTimer); }
      const backAt = Date.now();
      const triggerStageId = this.browserStageId;
      const triggerGen = this.browserStageGeneration;
      const triggerSession = this.browserSessionId;
      this.backFallbackTimer = setTimeout(() => {
        this.backFallbackTimer = -1;
        if (this.browserActuallyVisible() && !this.browserFloating && !this.webOverlayOpen &&
          this.browserStageId === triggerStageId && this.browserStageGeneration === triggerGen &&
          this.browserSessionId === triggerSession && Date.now() - backAt >= 750) {
          this.closeBrowserTab();
        }
      }, 800);
      return true;
    }
    // 页面若已经跑到站外（onLoadIntercept 的兜底没拦住），先把本地界面拉回来，
    // 不给用户留一个退不出去的白页。
    try {
      const current = this.controller.getUrl();
      if (current !== '' && this.url !== '' && !this.isLocalUrl(current)) {
        this.controller.loadUrl(this.url);
        return true;
      }
    } catch (error) { /* 控制器未就绪时按默认处理 */ }
    // 渲染进程被新窗口请求挂住时轮询会停（uiAliveAt 不再更新）：这时残留的浮层
    // 状态不可信，直接交给 Web 历史/系统，否则返回会被 pressEscape 一直吃掉。
    const alive = Date.now() - this.uiAliveAt < 2500;
    if (alive) {
      // 按浮层优先级逐层关闭：菜单 → 对话框（设置）→ 右侧栏/终端 → 左侧抽屉。
      if (this.webMenu) { this.closeMenu(); return true; }
      if (this.webDialog) { this.pressEscape(); return true; }
      if (this.shellStages.some((stage: ShellStage) => stage.visible) || this.activeAgentKey !== '' || this.webRight) { this.collapseRightSidebar(); return true; }
      if (this.webNav) { this.clickSidebarToggle(); return true; }
    }
    try {
      if (this.controller.accessBackward()) {
        this.controller.backward();
        return true;
      }
    } catch (error) { /* 控制器未就绪时退回系统默认行为 */ }
    return false;
  }

  // 同一轮使用同一份配置，避免重复读取和解析 harmony-native.json。
  private syncUiFlags(): void {
    if (!this.runtime || !this.context) { return; }
    const flags = this.runtime.readUiFlags();
    this.applyKeepAlive(flags.keepAlive);
    this.applySystemBars(flags.showSystemBars);
    const netFlags = this.runtime.readBrowserNetworkFlags();
    this.browserAllowIntranet = netFlags.allowIntranet;
    this.browserAllowAllPrivate = netFlags.allowAllPrivate;
  }

  private applyKeepAlive(want: boolean): void {
    const context = this.context;
    if (!context) { return; }
    if (!want) {
      this.keepAliveDenied = false;
      if (!this.keepAliveDesired && !this.keepAliveOn && !this.keepAliveInFlight) { return; }
      this.keepAliveDesired = false;
      this.keepAliveInFlight = false;
      this.keepAliveOn = false;
      this.keepAlive.stop(context).catch(() => {});
      return;
    }
    if (this.keepAliveOn || this.keepAliveInFlight || this.keepAliveDenied) { return; }
    this.keepAliveDesired = true;
    this.keepAliveInFlight = true;
    this.keepAlive.start(context).then((started: boolean) => {
      this.keepAliveInFlight = false;
      if (!this.keepAliveDesired) {
        this.keepAliveOn = false;
        return;
      }
      this.keepAliveOn = started;
      if (!started) { this.keepAliveDenied = true; }
    }).catch(() => {
      this.keepAliveInFlight = false;
      this.keepAliveDenied = true;
    });
  }

  // 系统栏开关（同一个镜像文件）：切换系统栏可见性，窗口始终全屏布局。
  // 与 EntryAbility 的初始设置走同一套语义。
  private applySystemBars(want: boolean): void {
    const context = this.context;
    if (!context) { return; }
    if (this.systemBarsApplied && want === this.systemBarsOn) { return; }
    this.systemBarsApplied = true;
    this.systemBarsOn = want;
    window.getLastWindow(context).then((win: window.Window) => {
      if (this.destroyed) { return; }
      this.applyWindowMode(win);
      // 布局模式/可见性变了，重新取避让区并同步栏色。
      this.applyBars(this.barDark, this.barBg);
    }).catch(() => {});
  }

  // 沉浸式 / 非沉浸式靠系统栏可见性区分（窗口始终全屏布局，不切回安全区）：
  //   沉浸式：隐藏系统栏，日常只留主题背景；系统栏由系统在顶部下滑时临时露出。
  //   非沉浸式：显示系统状态栏，内容下移到状态栏下方。
  private applyWindowMode(win: window.Window): void {
    try { win.setWindowLayoutFullScreen(true); } catch (error) { /* 忽略 */ }
    setSystemBarVisible(win, this.systemBarsOn);
    this.updateInsets(win);
  }

  // 系统主题变化时先按系统色把状态栏/导航栏刷成同色，避免 Web 还没加载时的白条。
  private followSystemBars(): void {
    // mediaquery 在这台设备上会返回错误的 matches，先用 Ability 的配置色模式定基调；
    // 这里拿不准就会让底层背景停留在浅色，键盘滑入时露出白块。
    try {
      const dark = this.context?.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      this.barDark = dark;
      this.applyBars(dark, dark ? '#101113' : '#F7F7F0');
    } catch (error) { /* 取不到配置就保持默认 */ }
    try {
      const mq = mediaquery.matchMediaSync('(dark-mode: true)');
      this.darkModeQuery = mq;
      // 不采用 mq.matches 的初始值：它可能和真实系统色不一致，交给页面同步兜底。
      mq.on('change', this.darkModeHandler);
    } catch (error) { /* 取系统主题失败就保持默认 */ }
  }

  // 官方 Web GUI 的主题可以手动切换，读取页面主题来同步系统栏。
  private syncBarsFromPage(): void {
    if (this.url === '') { return; }
    try {
      // 依次试 body、html、DSH 的 CSS 变量：任何一个是实色就用它，
      // 这样系统栏和页面背景是同一个颜色，不会出现「深色主题下栏更浅」。
      const script =
        "(function(){var d=document.documentElement,b=document.body;if(!d||!b)return '{}';" +
        "var pick=function(c){return c&&c!=='transparent'&&c.indexOf('rgba(0, 0, 0, 0)')<0&&c.indexOf('rgba(0,0,0,0)')<0;};" +
        "var cands=[getComputedStyle(b).backgroundColor,getComputedStyle(d).backgroundColor," +
        "getComputedStyle(d).getPropertyValue('--dsw-alias-bg-base').trim()," +
        "getComputedStyle(d).getPropertyValue('--dsw-alias-bg-l1').trim()];" +
        "var bg='';for(var i=0;i<cands.length;i++){if(pick(cands[i])){bg=cands[i];break;}}" +
        "var scheme=d.style.colorScheme||getComputedStyle(d).colorScheme;" +
        "var dark=scheme==='dark'||(scheme!=='light'&&window.matchMedia('(prefers-color-scheme: dark)').matches);" +
        "return JSON.stringify({dark:dark,bg:bg});})()";
      this.controller.runJavaScript(script).then((result: string) => {
        try {
          // ArkWeb 的 runJavaScript 有时把字符串结果再 JSON 编码一层（外层带引号），
          // 只解一次会得到 string，parsed.dark 恒为 undefined，背景就永远停在浅色回退值。
          let text: string = result;
          if (text.startsWith('"')) {
            try { text = JSON.parse(text) as string; } catch (error) { /* 不是双层编码 */ }
          }
          const parsed = JSON.parse(text) as Record<string, string | boolean>;
          const dark = parsed.dark === true;
          // 页面返回 rgb()，barBg 保存十六进制色。比较前也要应用相同的回退色。
          const color = typeof parsed.bg === 'string' ? this.normalizeColor(parsed.bg) : '';
          const bg = color || (dark ? '#101113' : '#F7F7F0');
          if (dark === this.barDark && bg === this.barBg && this.appliedBarRevision === windowModeRevision()) { return; }
          this.applyBars(dark, bg);
        } catch (error) { /* 页面还没就绪 */ }
      }).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }

  // ArkUI 的 backgroundColor / setWindowBackgroundColor 只认 #RRGGBB（或 #AARRGGBB）。
  // 页面里 getComputedStyle 返回的是 "rgb(16, 17, 19)"，直接传下去会被当成非法颜色，
  // 底层回落到白色——软键盘滑入时露出的那块白就是这一层。
  private normalizeColor(color: string): string {
    const text = color.trim();
    if (text === '') { return ''; }
    if (/^#[0-9a-fA-F]{6}$/.test(text)) { return text.toUpperCase(); }
    const rgb = /^rgba?\(\s*(\d{1,3})\s*,\s*(\d{1,3})\s*,\s*(\d{1,3})/.exec(text);
    if (rgb) {
      const values: number[] = [Number(rgb[1]), Number(rgb[2]), Number(rgb[3])];
      let out = '#';
      for (const value of values) {
        if (!Number.isFinite(value)) { return ''; }
        const clamped = Math.max(0, Math.min(255, Math.round(value)));
        out += clamped.toString(16).padStart(2, '0');
      }
      return out.toUpperCase();
    }
    return '';
  }

  // window.open / <a target="_blank"> 在 ArkWeb 里都走「新窗口」通道：没有处理器时
  // 渲染进程会被挂住（白屏）。文档开始时已经注入 BRIDGE_DOCUMENT_SCRIPT，这里在
  // 页面加载完再补一次，覆盖文档起点注入失败（例如页面被替换）的情况。
  private installPopupBridge(): void {
    try {
      const current = this.controller.getUrl();
      if (!this.isLocalUrl(current)) { return; }
      this.controller.runJavaScript(this.bridgeDocumentScript()).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }
  // 把文档起点脚本里的 nonce 占位符换成当前实例的随机值；脚本内容变了，
  // ArkWeb 也不会把它当成重复脚本跳过首次注入。
  private bridgeDocumentScript(): string {
    return BRIDGE_DOCUMENT_SCRIPT.replace('__DSH_NONCE__', JSON.stringify(this.bridgeNonce));
  }
  private openExternal(url: string): void {
    if (!/^https?:\/\//i.test(url)) { return; }
    const context = this.context;
    if (!context) { return; }
    try { context.openLink(url).catch(() => {}); } catch (error) { /* 没有可用浏览器 */ }
  }
  // 当前 Web 服务的 origin（http://127.0.0.1:<port>）。页面自己发起的站内请求
  // 必须放行，其余主框架导航一律交给系统浏览器，避免 Web 组件跑出本地界面。
  private localOrigin(): string {
    if (this.url === '') { return ''; }
    try {
      const parsed = new url.URL(this.url);
      return parsed.origin;
    } catch (error) { return ''; }
  }
  private localPortNumber(): number {
    if (this.url === '') { return 0; }
    try {
      return Number(new url.URL(this.url).port) || 0;
    } catch (error) { return 0; }
  }
  // 用 URL 解析后比较 origin，避免 `http://127.0.0.1:8080.evil.com` 这类前缀绕过。
  private isLocalUrl(target: string): boolean {
    const origin = this.localOrigin();
    if (origin === '') { return false; }
    try {
      const parsed = new url.URL(target);
      const scheme = parsed.protocol.toLowerCase().replace(/:$/, '');
      return (scheme === 'http' || scheme === 'https') && parsed.origin === origin;
    } catch (error) { return false; }
  }
  // javascriptOnDocumentStart 只注入本地 origin；url 未就绪时返回空数组（不注入），
  // 不用 '*' 兜底。
  private documentScriptRules(): string[] {
    const origin = this.localOrigin();
    return origin === '' ? [] : [origin];
  }
  // javaScriptProxy.permission：对象级只放行本地 http origin，端口取运行时值。
  // 端口解析不到时给空列表，等于 DSH 桥不可用（页面处于异常状态，宁可失败关闭）。
  private proxyPermission(): string {
    let port = '';
    try {
      if (this.url !== '') {
        const parsed = new url.URL(this.url);
        port = parsed.port;
      }
    } catch (error) { port = ''; }
    if (port === '') { return '{"javascriptProxyPermission":{"urlPermissionList":[],"methodList":[]}}'; }
    return '{"javascriptProxyPermission":{"urlPermissionList":[{"scheme":"http","host":"127.0.0.1"' +
      ',"port":' + JSON.stringify(port) + ',"path":""}],"methodList":[]}}';
  }
  // 文件名只保留最后一段并去掉文件系统非法字符：系统保存框的 newFileNames 不接受路径。
  private safeFileName(name: string): string {
    let base = name;
    const slash = base.lastIndexOf('/');
    if (slash >= 0) { base = base.slice(slash + 1); }
    base = base.replace(/[\\/:*?"<>|]/g, '_').trim();
    if (base === '' || base === '.' || base === '..') { base = 'download'; }
    return base;
  }
  private nameFromUrl(url: string): string {
    try {
      const clean = url.split('#')[0].split('?')[0];
      const base = decodeURIComponent(clean.slice(clean.lastIndexOf('/') + 1));
      return base === '' ? 'download' : base;
    } catch (error) { return 'download'; }
  }
  // javaScriptProxy：页面把下载内容分片送过来。分片齐了才弹保存框，避免用户
  // 选完位置还要等数据；写盘结束后用 __dshSaveDone 把路径回给页面的 Promise。
  // 分片必须带本次启动的 nonce 前缀；并对单分片、总字节、并发任务数设上限。
  onDownloadChunk(id: string, name: string, mime: string, total: number, seq: number, chunk: string): boolean {
    if (id.indexOf(this.bridgeNonce + ':') !== 0) { return false; }
    if (id === '' || total <= 0 || total > 4096 || seq < 0 || seq >= total) { return false; }
    if (chunk.length > DOWNLOAD_CHUNK_LIMIT) { return false; }
    const chunkBytes = this.base64Bytes(chunk);
    if (chunkBytes > DOWNLOAD_BYTES_LIMIT) { return false; }
    this.cleanupDownloads();
    let job = this.downloads.get(id);
    if (job === undefined) {
      if (this.downloads.size >= DOWNLOAD_JOB_LIMIT) { return false; }
      const parts: string[] = [];
      const filled: boolean[] = [];
      for (let i = 0; i < total; i++) { parts.push(''); filled.push(false); }
      const created: DownloadJob = {
        name: name, mime: mime, total: total, got: 0, bytes: 0, createdAt: Date.now(),
        parts: parts, filled: filled
      };
      this.downloads.set(id, created);
      job = created;
    }
    if (job.total !== total) { return false; }
    const oldBytes = job.filled[seq] ? this.base64Bytes(job.parts[seq]) : 0;
    const nextJobBytes = job.bytes - oldBytes + chunkBytes;
    const nextTotalBytes = this.downloadTotalBytes - oldBytes + chunkBytes;
    if (nextJobBytes > DOWNLOAD_BYTES_LIMIT || nextTotalBytes > DOWNLOAD_TOTAL_BYTES_LIMIT) {
      this.downloadTotalBytes = Math.max(0, this.downloadTotalBytes - job.bytes);
      this.downloads.delete(id);
      return false;
    }
    if (!job.filled[seq]) {
      job.filled[seq] = true;
      job.got += 1;
    }
    job.parts[seq] = chunk;
    job.bytes = nextJobBytes;
    this.downloadTotalBytes = nextTotalBytes;
    if (job.got >= job.total) {
      this.downloadTotalBytes = Math.max(0, this.downloadTotalBytes - job.bytes);
      this.downloads.delete(id);
      const done = job;
      this.saveDownload(id, done).catch(() => { this.replyDownload(id, ''); });
    }
    return true;
  }
  // 分片任务可能永远等不到最后一个分片：按创建时间惰性清理，定时器兜底。
  private cleanupDownloads(): void {
    if (this.downloads.size === 0) { this.downloadTotalBytes = 0; return; }
    const now = Date.now();
    const expired: string[] = [];
    this.downloads.forEach((job: DownloadJob, id: string) => {
      if (now - job.createdAt >= DOWNLOAD_JOB_TIMEOUT) { expired.push(id); }
    });
    for (const id of expired) {
      const removed = this.downloads.get(id);
      if (removed !== undefined) {
        this.downloadTotalBytes = Math.max(0, this.downloadTotalBytes - removed.bytes);
      }
      this.downloads.delete(id);
    }
  }
  // 页面送来的分片是 base64 字符串：按长度估算解码后字节数（含 '=' 补齐）。
  private base64Bytes(chunk: string): number {
    const length = chunk.length;
    if (length === 0) { return 0; }
    let padding = 0;
    if (chunk.endsWith('==')) { padding = 2; } else if (chunk.endsWith('=')) { padding = 1; }
    return Math.max(0, Math.floor(length / 4) * 3 - padding);
  }
  private async saveDownload(id: string, job: DownloadJob): Promise<void> {
    const context = this.context;
    if (context === undefined) { this.replyDownload(id, ''); return; }
    const viewPicker = new picker.DocumentViewPicker(context);
    const selected = await viewPicker.save({ newFileNames: [this.safeFileName(job.name)] });
    if (selected.length === 0) { this.replyDownload(id, ''); return; }
    const helper = new util.Base64Helper();
    const file = fs.openSync(selected[0], fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
    try {
      let carry = '';
      for (let i = 0; i < job.parts.length; i++) {
        const isLast = i === job.parts.length - 1;
        let chunk = carry + job.parts[i];
        job.parts[i] = '';
        if (!isLast) {
          const rem = chunk.length % 4;
          if (rem !== 0) {
            carry = chunk.slice(chunk.length - rem);
            chunk = chunk.slice(0, chunk.length - rem);
          } else {
            carry = '';
          }
        } else {
          carry = '';
        }
        if (chunk.length === 0) { continue; }
        const bytes = helper.decodeSync(chunk);
        // 只写解码视图覆盖的字节。完整视图可直接复用底层缓冲区。
        const buffer = bytes.byteOffset === 0 && bytes.byteLength === bytes.buffer.byteLength
          ? bytes.buffer : bytes.buffer.slice(bytes.byteOffset, bytes.byteOffset + bytes.byteLength);
        let offset = 0;
        while (offset < buffer.byteLength) {
          const written = fs.writeSync(file.fd, offset === 0 ? buffer : buffer.slice(offset));
          if (written <= 0) { throw new Error('文件写入未完成'); }
          offset += written;
        }
        if (!isLast) {
          await new Promise<void>((resolve) => { setTimeout(resolve, 0); });
        }
      }
      fs.fsyncSync(file.fd);
    } finally { fs.closeSync(file); }
    this.replyDownload(id, selected[0]);
  }
  private replyDownload(id: string, path: string): void {
    try {
      this.controller.runJavaScript('window.__dshSaveDone(' + JSON.stringify(id) + ',' + JSON.stringify(path) + ')')
        .catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }
  // console 消息拿不到框架信息：http(s) 来源必须是本 Web 服务；拒绝 blob:/data:/
  // about:/javascript:/file: 等非本地来源，空来源仅在主框架仍位于本地 origin 时放行。
  private isLocalConsoleSource(sourceId: string): boolean {
    if (sourceId === '') {
      try { return this.isLocalUrl(this.controller.getUrl()); } catch (_error) { return false; }
    }
    const lower = sourceId.toLowerCase();
    if (lower.indexOf('http://') !== 0 && lower.indexOf('https://') !== 0) { return false; }
    try {
      const parsed = new url.URL(sourceId);
      return parsed.origin === this.localOrigin();
    } catch (error) { return false; }
  }
  // 页面 → 壳层：DSH 客户端插件把终端 tab 的 open/bounds/visible/close 以
  // `console.log('DSH_TERM:<nonce>:' + json)` 发过来，没有 JS 代理也能用。
  //
  private onShellStage(op: string, owner: string, message: Record<string, Object>): void {
    if (!/^shell-[0-9]{1,16}$/.test(owner)) return;
    const stage = this.shellStages.find((item: ShellStage) => item.owner === owner);
    if (op === 'open') {
      if (!stage) {
        const cwd = typeof message['cwd'] === 'string' ? message['cwd'] as string : '';
        this.shellStages = this.shellStages.concat([new ShellStage(owner, cwd)]);
      }
      return;
    }
    if (!stage) return;
    if (op === 'close') {
      this.shellStages = this.shellStages.filter((item: ShellStage) => item.owner !== owner);
    } else if (op === 'visible') {
      stage.visible = stage.started && message['visible'] === true;
    } else if (op === 'bounds') {
      const left = this.parseFiniteCoord(message['left'], -100000, 100000);
      const top = this.parseFiniteCoord(message['top'], -100000, 100000);
      const width = this.parseFiniteCoord(message['width'], 0, 100000);
      const height = this.parseFiniteCoord(message['height'], 0, 100000);
      if (left === null || top === null || width === null || height === null) return;
      stage.visible = message['visible'] === true && width > 1 && height > 1;
      if (!stage.visible) return;
      stage.left = left;
      stage.top = top;
      stage.width = width;
      stage.height = height;
      stage.started = true;
    } else if (op === 'focus' && stage.visible && this.webReady && !this.webOverlayOpen) {
      try { this.getUIContext().getFocusController().requestFocus(owner); } catch (error) { /* 未挂载 */ }
    }
  }

  private closeShell(owner: string): void {
    // Bash 退出后的原生关闭按钮也走 DSH 的标签关闭回调。
    const script = 'location.origin===' + JSON.stringify(this.localOrigin()) +
      ' && window.__dshNonce===' + JSON.stringify(this.bridgeNonce) +
      ' && window.__dshCloseShell && window.__dshCloseShell(' + JSON.stringify(owner) + ')';
    this.controller.runJavaScript(script).catch(() => {});
  }

  // 把页面上报矩形裁到当前容器，屏幕旋转或键盘改变大小后也重新裁剪。
  private browserClipLeft(): number { return Math.max(0, Math.min(this.stageWidth, this.browserLeft)); }
  private browserViewportHeight(): number {
    return Math.max(0, this.stageHeight - this.insetTop - this.insetBottom);
  }
  private browserClipTop(): number { return Math.max(0, Math.min(this.browserViewportHeight(), this.browserTop)); }
  private browserClipWidth(): number {
    return Math.max(0, Math.min(this.stageWidth, this.browserLeft + this.browserWidth) - this.browserClipLeft());
  }
  private browserClipHeight(): number {
    return Math.max(0, Math.min(this.browserViewportHeight(), this.browserTop + this.browserHeight) - this.browserClipTop());
  }
  // 浏览器 Web 的尺寸固定在侧栏“完全打开”时的大小。侧栏推开/收起时页面里
  // 的浏览器 tab 只是被 translateX 平移，DOM 矩形的宽高不变；这里直接使用
  // 完整矩形并裁到主 Web 视口，避免按可见裁剪区逐帧缩放 ArkWeb 视口，
  // 导致网页重排、卡顿以及截图/坐标点击不一致。
  private browserMeasurementCurrent(): boolean {
    // 可见时优先采用正在上报的 DOM 矩形。旋转时 DOM resize 和 ArkUI
    // onAreaChange 顺序不确定，不能因最后一次 DOM 上报较早而一直隐藏。
    return this.browserVisible || (Math.abs(this.measuredWindowWidth - this.stageWidth) < 1 &&
      Math.abs(this.measuredWindowHeight - (this.stageHeight - this.insetTop - this.insetBottom)) < 1);
  }
  private browserOpenWidth(): number {
    if (this.browserWidth > 1 && this.browserMeasurementCurrent()) {
      return this.stageWidth > 1 ? Math.min(this.stageWidth, this.browserWidth) : this.browserWidth;
    }
    if (this.stageWidth > 1) {
      // 手机窄屏上 DSH 右侧栏自动全屏；宽屏首次打开前按默认比例估算。
      return this.stageWidth < 768 ? this.stageWidth : Math.max(300, Math.round(this.stageWidth * 0.45));
    }
    return 400;
  }
  private browserOpenHeight(): number {
    const viewportHeight = Math.max(0, this.stageHeight - this.insetTop - this.insetBottom);
    if (this.browserHeight > 1 && this.browserMeasurementCurrent()) {
      return viewportHeight > 1 ? Math.min(this.browserHeight, viewportHeight) : this.browserHeight;
    }
    // 右侧栏完全打开时的 tab 内容区高度 = 主 Web 视口高度 - DSH dockkit 的 38vp 标签条。
    return viewportHeight > 38 ? viewportHeight - 38 : 600;
  }
  private browserActuallyVisible(): boolean {
    // 浏览器展示只取决于自身有效 stage、未被页面浮层（菜单/对话框/导航抽屉）遮挡
    // 以及有效裁剪区域，不再与终端或其他侧栏组件硬编码互斥。
    return this.webReady && this.showBrowser && this.browserStageId !== '' &&
      this.browserVisible && !this.webOverlayOpen &&
      this.browserClipWidth() > 1 && this.browserClipHeight() > 1;
  }
  private browserAvailable(): boolean {
    // 后台不再等于不可用：桥保留，auto / danger-full-access 下操作照常放行。
    // 需要人工确认的路径在 host.authorize 里单独按前景失败关闭。
    return this.webReady && this.showBrowser && this.browserSessionId !== '';
  }
  // 从未打开侧栏时也要让 Web 落在窗口内。收起时置于不透明主界面下，
  // 不依赖离屏组件的首帧绘制，也不拿平移动画最后一帧的位置作为停放位置。
  private browserStageLeft(): number {
    if (this.browserActuallyVisible()) { return this.browserClipLeft(); }
    return Math.max(0, this.stageWidth - this.browserOpenWidth());
  }

  private closeBrowser(): void {
    if (this.backFallbackTimer >= 0) { clearTimeout(this.backFallbackTimer); this.backFallbackTimer = -1; }
    this.stopBrowserAgent('浏览器已关闭，浏览器 Agent 已停止。');
    // 只清数据、回空白页并隐藏，不卸载隐藏 Web：应用在后台时无法新挂载并
    // attach 一个 BrowserView，保留实例才能让下一次工具调用直接重连。
    this.browserControl.reset();
    this.browserVisible = false;
    this.browserFloating = false;
    this.browserStageId = '';
    this.measuredWindowWidth = 0;
    this.measuredWindowHeight = 0;
    this.browserInUse = false;
    this.closeBrowserTab();
  }
  private browserStatusBarVisible(): boolean {
    return this.webReady && this.url !== '' && this.showBrowser && this.browserInUse && !this.browserVisible;
  }
  private browserStatusBarHeight(): number {
    return this.browserStatusBarVisible() ? 36 : 0;
  }
  // 用户点状态条“查看”：通过页面插件的 sidebarRight 服务打开同一个共享浏览器标签。
  private showBrowserTab(): void {
    if (!this.webReady || this.browserSessionId === '') { return; }
    const session = this.browserSessionId;
    try {
      this.controller.runJavaScript(
        '(function(){try{return typeof window.__dshShowAgentBrowser === "function" && window.__dshShowAgentBrowser(' +
        JSON.stringify(session) + ');}catch(e){return false;}})()'
      ).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }
  // 标签的 × 和原生“关闭”只关闭这个标签，不改变浏览器实例、页面、数据或中继。
  private closeBrowserTab(): void {
    if (!this.webReady || this.browserSessionId === '') { return; }
    const session = this.browserSessionId;
    try {
      this.controller.runJavaScript(
        '(function(){try{if(typeof window.__dshCloseAgentBrowserTabs === "function" && window.__dshCloseAgentBrowserTabs(' +
        JSON.stringify(session) + '))return true;if(typeof window.__dshBrowserClosed === "function"){window.__dshBrowserClosed();return true;}return false;}catch(e){return false;}})()'
      ).catch(() => {});
    } catch (error) { /* Web 未挂载 */ }
  }

  private resetBrowserStageState(): void {
    this.clearAgentTerminals();
    if (this.backFallbackTimer >= 0) { clearTimeout(this.backFallbackTimer); this.backFallbackTimer = -1; }
    this.browserStageId = '';
    this.browserStageGeneration = 0;
    this.browserStageSeq = 0;
    this.browserVisible = false;
    this.browserFloating = false;
    this.browserLaunchId = '';
    this.browserLaunchSession = '';
    this.shellStages = [];
    this.webMenu = false;
    this.webDialog = false;
    this.webNav = false;
    this.webRight = false;
    this.webOverlayOpen = false;
  }

  private parseBrowserStageId(raw: Object | undefined): string {
    return typeof raw === 'string' && /^[A-Za-z0-9_-]{1,64}$/.test(raw) ? raw : '';
  }

  private parsePositiveInt(raw: Object | undefined, maxValue: number): number {
    if (typeof raw !== 'number') { return 0; }
    return Number.isSafeInteger(raw) && raw > 0 && raw <= maxValue ? raw : 0;
  }

  private parseFiniteCoord(raw: Object | undefined, minValue: number, maxValue: number): number | null {
    if (typeof raw !== 'number' || !Number.isFinite(raw)) { return null; }
    return raw >= minValue && raw <= maxValue ? raw : null;
  }

  // 仅用于布局与 stage 生命周期排序，绝不作为控制授权凭据。
  // 限制 generation 上限与单次跳跃步长，防止异常/恶意消息推进至 MAX_SAFE_INTEGER 锁死后续合法 stage。
  private acceptBrowserStage(stageId: string, generation: number, seq: number, allowNewStage: boolean): boolean {
    if (stageId === '' || generation <= 0 || seq <= 0) { return false; }
    if (generation < this.browserStageGeneration) { return false; }
    if (generation === this.browserStageGeneration) {
      if (this.browserStageId === '' || stageId !== this.browserStageId) { return false; }
      if (seq <= this.browserStageSeq) { return false; }
      this.browserStageSeq = seq;
      return true;
    }
    if (!allowNewStage) { return false; }
    if (generation - this.browserStageGeneration > 64) { return false; }
    this.browserStageId = stageId;
    this.browserStageGeneration = generation;
    this.browserStageSeq = seq;
    return true;
  }

  private clearAgentTerminals(): void {
    this.agentChannels.forEach((channel: AgentTerminal) => channel.close());
    this.agentChannels.clear();
    this.agentKeys = [];
    this.activeAgentKey = '';
  }

  private async exchangeAgentTerminal(key: string, command: AgentTerminalCommand): Promise<string> {
    if (this.destroyed || !this.agentChannels.has(key) || !this.isLocalUrl(this.controller.getUrl())) return '';
    if ((command.type === 'write' || command.type === 'resize') &&
      (key !== this.activeAgentKey || !this.webReady || this.webOverlayOpen || !this.browserHostForeground)) return '';
    // 页面可能在 runJavaScript 排队期间发生导航。只在原主文档对应的 attach 上交换数据。
    const script = '(window.top===window && location.origin===' + JSON.stringify(this.localOrigin()) +
      ' && window.__dshNonce===' + JSON.stringify(this.bridgeNonce) +
      ' && typeof window.__dshAgentTerminal==="function") ? window.__dshAgentTerminal(' +
      JSON.stringify(key) + ',' + JSON.stringify(command) + ') : ""';
    return await this.controller.runJavaScript(script);
  }

  private onAgentStage(op: string, key: string, message: Record<string, Object>): void {
    if (!/^at-[a-f0-9-]{36}$/i.test(key)) return;
    const channel = this.agentChannels.get(key);
    if (op === 'agentData') {
      channel?.wake();
      return;
    }
    if (op === 'agentHidden' || op === 'agentClose') {
      if (this.activeAgentKey === key) this.activeAgentKey = '';
      if (op === 'agentClose' && channel) {
        channel.close();
        this.agentChannels.delete(key);
        this.agentKeys = this.agentKeys.filter((id: string) => id !== key);
      }
      return;
    }
    const left = this.parseFiniteCoord(message['left'], -100000, 100000);
    const top = this.parseFiniteCoord(message['top'], -100000, 100000);
    const width = this.parseFiniteCoord(message['width'], 0, 100000);
    const height = this.parseFiniteCoord(message['height'], 0, 100000);
    if (left === null || top === null || width === null || height === null || width <= 1 || height <= 1) return;
    if (!channel) {
      this.agentChannels.set(key, new AgentTerminal(key, (id: string, command: AgentTerminalCommand): Promise<string> =>
        this.exchangeAgentTerminal(id, command)));
      this.agentKeys = this.agentKeys.concat([key]);
    }
    this.agentLeft = left;
    this.agentTop = top;
    this.agentWidth = width;
    this.agentHeight = height;
    this.activeAgentKey = key;
  }

  private onTermBridge(text: string): void {
    const prefix = 'DSH_TERM:' + this.bridgeNonce + ':';
    if (text.length > 8192 || text.indexOf(prefix) !== 0) { return; }
    try {
      const parsed: Object = JSON.parse(text.slice(prefix.length)) as Object;
      if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) { return; }
      const message = parsed as Record<string, Object>;
      const op = typeof message['op'] === 'string' ? message['op'] as string : '';
      const owner = typeof message['owner'] === 'string' ? message['owner'] as string : '';
      const stageId = this.parseBrowserStageId(message['stageId']);
      const stageGeneration = this.parsePositiveInt(message['generation'], 1000000);
      const stageSeq = this.parsePositiveInt(message['seq'], 10000000);
      if (op === 'agentBounds' || op === 'agentHidden' || op === 'agentClose' || op === 'agentData') {
        this.onAgentStage(op, stageId, message);
        return;
      } else if (op === 'browserOpen') {
        // 页面只能请求展示空面板，不能指定原生浏览器的初始地址。
        if (!this.acceptBrowserStage(stageId, stageGeneration, stageSeq, true)) { return; }
        this.showBrowser = true;
        this.browserInUse = true;
        this.browserVisible = false;
        if (!this.browserAgentConnected) { this.browserAgentMessage = ''; }
      } else if (op === 'browserBounds') {
        if (!this.acceptBrowserStage(stageId, stageGeneration, stageSeq, false)) { return; }
        const label = message['sessionId'];
        const sessionId = typeof label === 'string' && /^[A-Za-z0-9_-]{1,128}$/.test(label) ? label : '';
        if (sessionId !== this.browserSessionId) {
          this.browserSessionId = sessionId;
          this.browserLaunchId = '';
          this.browserLaunchSession = '';
          if (this.browserBridge) { this.stopBrowserAgent('当前会话已变化，浏览器 Agent 已停止。'); }
        }
        const left = this.parseFiniteCoord(message['left'], -100000, 100000);
        const top = this.parseFiniteCoord(message['top'], -100000, 100000);
        const width = this.parseFiniteCoord(message['width'], 0, 100000);
        const height = this.parseFiniteCoord(message['height'], 0, 100000);
        if (left === null || top === null || width === null || height === null) { return; }
        // display:none 的隐藏会话会短暂上报 0×0；忽略这种矩形，保留最近一次
        // 完整尺寸。侧栏平移时宽高保持完整矩形，只更新位置和可见性。
        const hasRect = width > 1 && height > 1;
        if (hasRect) {
          this.browserLeft = left;
          this.browserTop = top;
          this.browserWidth = width;
          this.browserHeight = height;
          this.measuredWindowWidth = this.stageWidth;
          this.measuredWindowHeight = this.stageHeight - this.insetTop - this.insetBottom;
        }
        const nextVisible = message['visible'] === true && hasRect;
        if (nextVisible !== this.browserVisible && this.backFallbackTimer >= 0) {
          clearTimeout(this.backFallbackTimer); this.backFallbackTimer = -1;
        }
        this.browserVisible = nextVisible;
        this.browserFloating = nextVisible && message['isFloating'] === true;
        this.showBrowser = true;
      } else if (op === 'browserVisible') {
        if (!this.acceptBrowserStage(stageId, stageGeneration, stageSeq, false)) { return; }
        const nextVisible = message['visible'] === true;
        if (nextVisible !== this.browserVisible && this.backFallbackTimer >= 0) {
          clearTimeout(this.backFallbackTimer); this.backFallbackTimer = -1;
        }
        this.browserVisible = nextVisible;
        if (!nextVisible || message['unmounted'] === true) { this.browserFloating = false; }
        if (message['unmounted'] === true) { this.browserStageId = ''; }
      } else if (op === 'open' || op === 'bounds' || op === 'visible' || op === 'focus' || op === 'close') {
        this.onShellStage(op, owner, message);
      } else if (op === 'ui') {
        // 页面在浮层变化时立即推送（比轮询快），返回手势用这份状态。
        this.webNav = message['nav'] === true;
        this.webDialog = message['dialog'] === true;
        this.webMenu = message['menu'] === true;
        this.webRight = message['right'] === true;
        this.webOverlayOpen = this.webMenu || this.webDialog || this.webNav;
      } else if (op === 'openExternal') {
        const url = message['url'] as string;
        if (typeof url === 'string') { this.openExternal(url); }
      }
    } catch (error) { /* 不是桥消息，忽略 */ }
    this.browserControl.setVisible(this.browserAvailable());
  }

  private applyBars(dark: boolean, background: string): void {
    this.barDark = dark;
    this.barBg = background || (dark ? '#101113' : '#F7F7F0');
    this.appliedBarRevision = -1;
    const context = this.context;
    if (!context) { return; }
    window.getLastWindow(context).then((win: window.Window) => {
      if (this.destroyed) { return; }
      // 两种模式都是全屏布局：系统栏透明地盖在应用背景上，栏区露出的就是主题色。
      // 非沉浸式也走透明栏，避免设备把栏区刷成系统白底；显示与否由系统栏开关控制。
      try {
        win.setWindowSystemBarProperties({
          statusBarColor: '#00000000',
          navigationBarColor: '#00000000',
          statusBarContentColor: dark ? '#FFFFFF' : '#000000',
          navigationBarContentColor: dark ? '#FFFFFF' : '#000000'
        });
      } catch (error) { /* 忽略 */ }
      try {
        win.setWindowBackgroundColor(this.barBg);
        this.appliedBarRevision = windowModeRevision();
      } catch (error) {
        hilog.warn(0, 'DSH_THEME', 'window background failed: %{public}s %{public}s', this.barBg, (error as Error).message);
      }
      this.updateInsets(win);
    }).catch(() => {});
  }

  // 避让区在布局切换后会晚一帧才更新，而且横竖屏切换也要重算：轮询里周期性
  // 采样，避免只在启动时取到 0 导致内容压到前摄/手势条下面。
  private syncInsets(): void {
    const context = this.context;
    if (!context) { return; }
    window.getLastWindow(context).then((win: window.Window) => {
      if (this.destroyed) { return; }
      this.updateInsets(win);
    }).catch(() => {});
  }
  private updateInsets(win: window.Window): void {
    try {
      const system = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      const cutout = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_CUTOUT);
      const navigation = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_NAVIGATION_INDICATOR);
      // 挖孔 Rect 不一定贴着屏幕顶边，只取 height 会把交界线压到前摄中心；
      // 取 top + height 再留 IMMERSIVE_TOP_GAP 的余量，交界线才会落在前摄下方。
      const cutoutBottom = avoidAreaBottom(cutout.topRect) + IMMERSIVE_TOP_GAP;
      const statusBottom = avoidAreaBottom(system.topRect);
      // 非沉浸式显示状态栏，内容要让到状态栏（含前摄）下方；
      // 沉浸式状态栏隐藏，只让开前摄挖孔；机型没有独立挖孔避让区时退回状态栏高度。
      const topPx = cutout.topRect.height > 0
        ? Math.max(cutoutBottom, this.systemBarsOn ? statusBottom : 0)
        : Math.max(statusBottom + IMMERSIVE_TOP_GAP, 0);
      // 底部两种模式一致：内容让开手势条/导航栏就好，栏区本身由应用背景铺满，
      // 不再多留一条系统白边。
      const bottomPx = Math.max(system.bottomRect.height, navigation.bottomRect.height);
      const uiContext = this.getUIContext();
      const top = uiContext.px2vp(topPx);
      const bottom = uiContext.px2vp(bottomPx);
      if (Number.isFinite(top) && Math.abs(top - this.insetTop) > 0.5) { this.insetTop = top; }
      if (Number.isFinite(bottom) && Math.abs(bottom - this.insetBottom) > 0.5) { this.insetBottom = bottom; }
    } catch (error) { /* 拿不到避让区就不留边 */ }
  }

  private boot(): void {
    if (this.busy) { return; }
    this.stopBrowserAgent('运行时重启，浏览器 Agent 已停止。');
    this.busy = true;
    this.failed = '';
    this.url = '';
    this.detail = '';
    this.webReady = false;
    this.resetBrowserStageState();
    this.browserControl.setVisible(false);
    if (this.readyTimer >= 0) { clearTimeout(this.readyTimer); this.readyTimer = -1; }
    if (this.absoluteTimer >= 0) { clearTimeout(this.absoluteTimer); this.absoluteTimer = -1; }
    this.status = '正在准备本地运行时';
    this.watchUnpacking();
    this.start(1);
  }
  // 解包状态由运行时告诉我们：它在 ensure() 里判断运行时目录是否完整。
  // 启动页每 300ms 跟一次，避免把「首次启动」的提示常驻在普通冷启动上。
  private watchUnpacking(): void {
    if (this.bootTimer >= 0) { return; }
    this.bootTimer = setInterval(() => {
      this.applyUnpacking(this.runtime?.isInstalling === true);
    }, 300);
  }
  // 解包会同步阻塞 UI 线程：回调在阻塞前先把状态交出来，轮询只作为兜底。
  private applyUnpacking(active: boolean): void {
    if (active === this.unpacking) { return; }
    this.unpacking = active;
    if (active) {
      this.status = '正在解包官方引擎、Python 与 Vim';
    } else if (this.status === '正在解包官方引擎、Python 与 Vim') {
      this.status = '正在启动本地运行时';
    }
  }
  private stopUnpackingWatch(): void {
    if (this.bootTimer >= 0) { clearInterval(this.bootTimer); this.bootTimer = -1; }
    if (this.unpacking) { this.unpacking = false; }
  }

  // 首个会话挂载 = 工作区恢复完成，输入框、右栏按钮和返回手势的 DOM 都已稳定。
  private markWebReady(): void {
    if (this.webReady) { return; }
    if (BuildProfile.DEBUG && this.bootPerfAt > 0) {
      console.info(`[boot-perf] index.webReady +${(Date.now() - this.bootPerfAt).toString()}ms`);
    }
    this.webReady = true;
    this.status = '';
    this.busy = false;
    if (this.readyTimer >= 0) { clearTimeout(this.readyTimer); this.readyTimer = -1; }
    if (this.absoluteTimer >= 0) { clearTimeout(this.absoluteTimer); this.absoluteTimer = -1; }
    this.settleQuarantine();
    // 自动恢复插件可能触发新一轮启动。
    if (this.webReady) { this.runtime?.schedulePostBootMaintenance(); }
  }

  // 安全模式停用的插件：崩溃/看门狗导致的隔离自动恢复一次（恢复后重启引擎），
  // 插件自身加载失败导致的隔离则保留，并在 Web 上显示可手动恢复的提示条。
  private settleQuarantine(): void {
    const guard = this.guard;
    if (!guard || !guard.hasQuarantine()) {
      this.quarantineCount = 0;
      return;
    }
    if (!this.autoRestoreScheduled && guard.canAutoRestore()) {
      this.autoRestoreScheduled = true;
      guard.markAutoRestoreAttempted();
      const error = guard.restoreLastQuarantine();
      if (error === '') {
        // 插件目录已移回 profile，需要重启引擎才会重新加载。
        this.quarantineCount = 0;
        this.quarantineError = '';
        this.boot();
        return;
      }
      this.quarantineError = error;
    }
    this.quarantineCount = guard.quarantineCount();
  }

  // 提示条上的「恢复」：与启动页的恢复按钮走同一条路径。
  private restoreFromBanner(): void {
    const guard = this.guard;
    if (!guard) { return; }
    const error = guard.restoreLastQuarantine();
    if (error !== '') {
      this.quarantineError = error;
      this.quarantineCount = guard.quarantineCount();
      return;
    }
    this.quarantineCount = 0;
    this.quarantineError = '';
    this.boot();
  }

  // 兜底只从「官方前端已经挂载出首页」开始计时，不能从 URL 就绪时计时：
  // 冷启动时 Node/JITless + 插件加载本身可能超过 20 秒，过早放行会把
  // 「选择一个工作区开始」的半成品页露出来。首页出现后 60 秒仍无会话才放行。
  private armReadyFallback(): void {
    if (this.readyTimer >= 0) { return; }
    this.readyTimer = setTimeout(() => {
      this.readyTimer = -1;
      if (this.url !== '' && this.failed === '') { this.markWebReady(); }
    }, 60000);
  }

  // 极端兜底：Web 页面连首页都没挂出来（无 onErrorReceive 的挂死）时，
  // 不能让启动页无限盖住界面。只在 URL 就绪后计时，正常冷启动远早于此。
  private armAbsoluteFallback(): void {
    if (this.absoluteTimer >= 0) { return; }
    this.absoluteTimer = setTimeout(() => {
      this.absoluteTimer = -1;
      if (this.url !== '' && this.failed === '') { this.markWebReady(); }
    }, 120000);
  }

  // 运行时目录被改坏（少文件、半棵树）时的两种症状：模块找不到、启动器写不进去。
  // 这类错误重试同一个目录没有意义，必须整棵重解。
  private isRuntimeCorrupt(message: string): boolean {
    return /Cannot find (module|package)|ERR_MODULE_NOT_FOUND|failed to import|启动器写入失败|解包失败/.test(message);
  }

  // 用户插件（profile 层）造成的启动失败：模块解析不到、bundle 解析不到。
  private isPluginFailure(message: string): boolean {
    return /Cannot find (module|package)|ERR_MODULE_NOT_FOUND|failed to import|cannot resolve profile bundle/.test(message);
  }

  private async start(attempt: number): Promise<void> {
    try {
      const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
      this.context = context;
      if (!this.runtime) { this.runtime = new NativeRuntime(context); }
      if (!this.guard) { this.guard = new PluginGuard(context); }
      const guard = this.guard;
      if (attempt === 1 && guard.lastBootFailed()) {
        // 上一次启动没走到界面：先按安全模式起，只留内置 bundle，
        // 让用户能进界面处理插件，而不是卡在启动失败。
        const outcome = guard.quarantine('上次启动未完成');
        if (outcome.moved.length > 0 || outcome.patchQuarantined) {
          this.status = outcome.moved.length > 0
            ? '安全模式：已临时停用 ' + outcome.moved.length.toString() + ' 个插件'
            : '安全模式：已临时清理 cordis.patch.yml 中的第三方配置';
        }
        if (outcome.error !== '') {
          // 隔离有残留（目录不存在/移动失败/状态写不进）时提示出来，别静默。
          this.detail = (this.detail + '隔离插件：' + outcome.error + '\n').slice(-1200);
        }
      }
      guard.markBootStarted();
      const url = await this.runtime.startWebUI((text: string) => {
        this.status = '正在启动官方 Web 服务';
        this.detail = (this.detail + text).slice(-1200);
      }, (active: boolean) => {
        this.applyUnpacking(active);
      });
      guard.markBootSucceeded();
      if (BuildProfile.DEBUG && this.bootPerfAt > 0) {
        console.info(`[boot-perf] index.urlReady +${(Date.now() - this.bootPerfAt).toString()}ms`);
      }
      this.status = '正在加载官方界面';
      this.url = url;
      this.webReady = false;
    this.browserControl.setVisible(false);
      this.armAbsoluteFallback();
      this.stopUnpackingWatch();
      // onPageEnd 不一定每次都触发；启动后先同步一次并挂上轮询，避免背景色一直停在启动回退色。
      this.syncBarsFromPage();
      if (this.barTimer < 0) {
        this.barTimer = setInterval(() => { this.syncBarsFromPage(); this.syncInsets(); }, 2000);
      }
      // 界面就绪后再处理保活，避免权限弹窗挡住首屏；之后每 3 秒跟一次插件设置。
      this.syncUiFlags();
      if (this.keepAliveTimer < 0) {
        this.keepAliveTimer = setInterval(() => { this.syncUiFlags(); }, 3000);
      }
    } catch (error) {
      const message = (error as Error).message;
      if (attempt <= 2 && this.isPluginFailure(message) && this.guard) {
        // 先怀疑用户插件：隔离第三方 bundle 再试一次，运行时目录不动。
        this.status = '插件导致启动失败，正在停用用户插件后重试';
        this.detail = message;
        const outcome = this.guard.quarantine(message.slice(0, 200));
        if (outcome.moved.length > 0 || outcome.patchQuarantined) {
          try {
            await this.start(3);
            return;
          } catch (second) {
            this.failed = '停用插件后仍失败：' + (second as Error).message;
            this.status = '启动失败';
            this.stopUnpackingWatch();
            this.busy = false;
            return;
          }
        }
        if (outcome.error !== '') {
          // 隔离没成功（例如包目录已损坏）：保留原始启动错误，同时说明为什么没重试。
          this.detail = (message + '\n隔离插件失败：' + outcome.error).slice(-1200);
        }
      }
      if (attempt === 1 && this.isRuntimeCorrupt(message)) {
        // 自动修复一次：删掉这棵运行时目录、重新解包。只做一次，避免死循环。
        this.status = '运行时目录损坏，正在重新解包';
        this.detail = message;
        try {
          await this.runtime?.repair((active: boolean) => {
            this.applyUnpacking(active);
          });
          await this.start(2);
          return;
        } catch (second) {
          this.failed = '自动重新解包后仍失败：' + (second as Error).message;
          this.status = '启动失败';
          this.stopUnpackingWatch();
          this.busy = false;
          return;
        }
      }
      this.failed = message;
      this.status = '启动失败';
      this.stopUnpackingWatch();
      this.busy = false;
    }
  }

  // 界面上的「重新解包运行时」：用户手动触发一次整棵重建。
  private async repairRuntime(): Promise<void> {
    if (this.busy) { return; }
    this.stopBrowserAgent('运行时修复，浏览器 Agent 已停止。');
    this.busy = true;
    this.failed = '';
    this.url = '';
    this.detail = '';
    this.webReady = false;
    this.resetBrowserStageState();
    this.browserControl.setVisible(false);
    if (this.readyTimer >= 0) { clearTimeout(this.readyTimer); this.readyTimer = -1; }
    if (this.absoluteTimer >= 0) { clearTimeout(this.absoluteTimer); this.absoluteTimer = -1; }
    this.status = '正在删除并重新解包运行时';
    this.watchUnpacking();
    try {
      await this.runtime?.repair((active: boolean) => {
        this.applyUnpacking(active);
      });
      await this.start(2);
    } catch (error) {
      this.failed = (error as Error).message;
      this.status = '启动失败';
      this.stopUnpackingWatch();
      this.busy = false;
    }
  }

  build() {
    Stack({ alignContent: Alignment.Center }) {
      // 即使主 Web 尚未创建、背景透明或页面重载，也不能露出下层的第三方页面。
      Row().width('100%').height('100%').backgroundColor(this.barDark ? '#202124' : '#FFFFFF')
        .hitTestBehavior(HitTestMode.None)
      if (this.url !== '') {
        // 沉浸式下系统栏是隐藏的，但挖孔/底部手势条仍会盖住页面：这里按
        // 避让区给 Web 让出上下两条（inset 为 0 时就是原来的满屏）。
        Column() {
        Web({ src: this.url, controller: this.controller })
          // 不开应用内新窗口：window.open 和 <a target="_blank"> 都由文档起点注入的
          // BRIDGE_DOCUMENT_SCRIPT 拦下并转给系统浏览器，内核不会拿到新窗口请求。
          .multiWindowAccess(false)
          .javaScriptAccess(true)
          // 下载走 javaScriptProxy：页面把分片交给 Index，落盘后再回路径。
          // permission 只放行运行时本地 origin（端口是动态的），第三方页面即使
          // 被加载也拿不到 dshNative。
          .javaScriptProxy({
            object: this.downloadSink,
            name: 'dshNative',
            methodList: ['put'],
            controller: this.controller,
            permission: this.proxyPermission()
          })
          // 必须在页面脚本之前装好附件上传钩子与外链/下载桥，否则 FileUploadRuntime
          // 已经选了 Worker 通道，而桌面外壳的扩展点也已经按「不存在」处理过了。
          // scriptRules 只给本地 origin，不再用 '*'：预览/内置浏览器里的第三方页面
          // 不应拿到壳层注入的桥与 nonce。
          .javaScriptOnDocumentStart([
            { script: WEB_COMPAT_DOCUMENT_SCRIPT, scriptRules: this.documentScriptRules() },
            { script: RESOURCE_URL_DOCUMENT_SCRIPT, scriptRules: this.documentScriptRules() },
            { script: UPLOAD_DOCUMENT_SCRIPT, scriptRules: this.documentScriptRules() },
            { script: this.bridgeDocumentScript(), scriptRules: this.documentScriptRules() }
          ])
          .domStorageAccess(true)
          // 页面不需要 file:// 与数据库存储；关掉后即使导航/注入被绕过也拿不到
          // 应用沙箱文件，减少 WebView 能力面。
          .databaseAccess(false)
          .fileAccess(false)
          // 关闭双指缩放：界面按视口宽度布局，缩放会把终端/侧栏的几何算乱。
          .zoomAccess(false)
          .imageAccess(true)
          .onlineImageAccess(true)
          // 跟随系统深浅色：页面里的 prefers-color-scheme 才跟手系统设置；
          // forceDarkAccess 必须关掉，否则 ArkWeb 会把页面再反色一遍。
          .darkMode(WebDarkMode.Auto)
          .forceDarkAccess(false)
          .width('100%')
          .height('100%')
          .backgroundColor(this.barBg)
          .onPageBegin(() => {
            this.resetBrowserStageState();
          })
          .onPageEnd(() => {
            // 静态页面加载完不等于界面可用：继续压着启动页，等 startUiWatch
            // 看到首个会话挂载后再放行。
            if (!this.webReady) {
              if (BuildProfile.DEBUG && this.bootPerfAt > 0) {
                console.info(`[boot-perf] index.onPageEnd +${(Date.now() - this.bootPerfAt).toString()}ms`);
              }
              this.status = '正在准备界面';
              this.sampleUiState();
            }
            this.stopUnpackingWatch();
            this.busy = false;
            this.syncBarsFromPage();
            this.installPopupBridge();
            if (this.barTimer < 0) {
              this.barTimer = setInterval(() => { this.syncBarsFromPage(); this.syncInsets(); }, 2000);
            }
          })
          // 页面里的终端插件用 console.log('DSH_TERM:<nonce>:' + json) 上报 tab 的状态。
          .onConsole((event: OnConsoleEvent) => {
            try {
              if (this.isLocalConsoleSource(event.message.getSourceId())) {
                this.onTermBridge(event.message.getMessage());
              }
            } catch (error) { /* 控制台消息不是桥消息 */ }
            return false;
          })
          // 主框架只允许留在本地 Web 服务：任何站外 http(s) 跳转都交给系统浏览器，
          // data:/blob:/javascript:/file: 等其它 scheme 一律直接拦截，避免 Web 组件
          // 显示一个加载不出来的白页或执行 app 侧不期望的导航。
          .onLoadIntercept((event: OnLoadInterceptEvent) => {
            try {
              const request = event.data;
              if (!request.isMainFrame()) { return false; }
              const target = request.getRequestUrl();
              if (target === '') { return true; }
              let protocol = '';
              try {
                const parsed = new url.URL(target);
                protocol = parsed.protocol.toLowerCase().replace(/:$/, '');
              } catch (error) { return true; }
              if (protocol !== 'http' && protocol !== 'https') { return true; }
              if (this.isLocalUrl(target)) { return false; }
              this.openExternal(target);
              return true;
            } catch (error) { return true; }
          })
          // http(s) 下载不经内核落盘：交给页面侧的保存桥，由壳层弹系统保存框。
          .onDownloadStart((event: OnDownloadStartEvent) => {
            try {
              if (!/^https?:/i.test(event.url)) { return; }
              const name = this.nameFromUrl(event.url);
              this.controller.runJavaScript(
                'window.__dshSaveUrl(' + JSON.stringify(event.url) + ',' + JSON.stringify(name) + ')'
              ).catch(() => {});
            } catch (error) { /* Web 未挂载 */ }
          })
          .onErrorReceive((event: OnErrorReceiveEvent) => {
            if (event && event.error && event.error.getErrorInfo()) {
              this.failed = event.error.getErrorInfo();
            }
          })
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.insetTop + this.browserStatusBarHeight(), bottom: this.insetBottom })
      }
      if (this.url === '' || !this.webReady) {
        Column({ space: 16 }) {
          Image($r('app.media.app_icon'))
            .width(88)
            .height(88)
            .borderRadius(22)
            .objectFit(ImageFit.Cover)
            .shadow({ radius: 20, color: '#33000000', offsetY: 6 })
          Column({ space: 6 }) {
            Text('Pocket Harness')
              .fontSize(28)
              .fontWeight(FontWeight.Medium)
              .fontColor(this.barDark ? '#DCEFE2' : '#1F3D2E')
            Text('DeepSeek Harness · 鸿蒙原生')
              .fontSize(12)
              .fontColor(this.barDark ? '#8FA396' : '#6B8474')
          }
          Text(this.status)
            .fontSize(15)
            .fontColor(this.barDark ? '#9FB8A8' : '#4C6B58')
            .textAlign(TextAlign.Center)
            .padding({ left: 24, right: 24 })
          if (this.failed !== '') {
            Text(this.failed)
              .fontSize(13)
              .fontColor(this.barDark ? '#F0A0A0' : '#8C2F2F')
              .textAlign(TextAlign.Center)
              .padding({ left: 24, right: 24 })
              .maxLines(8)
            Row({ space: 12 }) {
              Button('重试')
                .fontSize(15)
                .backgroundColor('#1F5D3A')
                .onClick(() => { this.boot(); })
              Button('重新解包运行时')
                .fontSize(15)
                .backgroundColor('#4C6B58')
                .onClick(() => { this.repairRuntime(); })
              if (this.guard !== undefined && this.guard.hasQuarantine()) {
                Button('恢复上次插件配置')
                  .fontSize(15)
                  .backgroundColor('#6B5B4C')
                  .onClick(() => {
                    const error = this.guard !== undefined ? this.guard.restoreLastQuarantine() : '插件的守门人未初始化';
                    // 恢复没完全成功时保留隔离记录并把原因显示出来，不重启引擎。
                    if (error !== '') {
                      this.failed = error;
                      this.status = '恢复插件失败';
                      return;
                    }
                    this.failed = '';
                    this.boot();
                  })
              }
            }
          } else {
            LoadingProgress()
              .width(48)
              .height(48)
              .color(this.barDark ? '#7FC79B' : '#1F5D3A')
            // 只有真的在解包时才说「首次启动」；普通冷启动只是等 Web 服务起来。
            Text(this.unpacking
              ? '首次启动会把官方引擎解包到应用沙箱，通常只需数秒，请保持应用在前台。'
              : (this.url === '' ? '正在启动本地运行时…' : '正在恢复上次会话与工作区…'))
              .fontSize(12)
              .fontColor(this.barDark ? '#8FA396' : '#7A8F81')
              .textAlign(TextAlign.Center)
              .padding({ left: 32, right: 32 })
          }
          if (this.detail !== '') {
            Text(this.detail)
              .fontSize(10)
              .fontColor(this.barDark ? '#7E8F84' : '#8FA396')
              .maxLines(6)
              .textAlign(TextAlign.Start)
              .padding({ left: 20, right: 20 })
          }
        }
        .width('100%')
        .height('100%')
        .padding({ top: this.insetTop, bottom: this.insetBottom })
        .justifyContent(FlexAlign.Center)
        .backgroundColor(this.barBg)
        // 启动页必须真正吃掉触摸：否则用户仍能点到下面半就绪的 Web UI。
        .hitTestBehavior(HitTestMode.Block)
        .zIndex(8)
      }
      // 安全模式仍有隔离插件时，在 Web 上压一条提示：主界面已经能用，但用户
      // 需要知道哪些插件被停用，并能一键恢复。
      if (this.webReady && this.quarantineCount > 0) {
        Column() {
          Column({ space: 4 }) {
            Row({ space: 10 }) {
              Text('安全模式：已停用 ' + this.quarantineCount.toString() + ' 个插件')
                .fontSize(12)
                .fontColor(this.barDark ? '#F0D9B5' : '#5A421F')
                .layoutWeight(1)
              Button('恢复插件')
                .fontSize(12)
                .height(28)
                .backgroundColor('#6B5B4C')
                .onClick(() => { this.restoreFromBanner(); })
            }
            if (this.quarantineError !== '') {
              Text(this.quarantineError)
                .fontSize(10)
                .fontColor(this.barDark ? '#F0A0A0' : '#8C2F2F')
                .maxLines(3)
            }
          }
          .width('100%')
          .padding({ left: 12, right: 12, top: 8, bottom: 8 })
          .backgroundColor(this.barDark ? '#E62A2A2E' : '#E6FFF6E0')
          .borderRadius(10)
        }
        .width('100%')
        .padding({ left: 16, right: 16 })
        .position({ x: 0, y: this.insetTop + this.browserStatusBarHeight() + 10 })
        .zIndex(5)
      }
      // 后台浏览器状态条：占用自己的顶部空间并下推主 Web，不覆盖正文或输入框；
      // 用户正在看浏览器（browserVisible）时不显示，查看和停止只由此处主动点击。
      if (this.browserStatusBarVisible()) {
        Row({ space: 8 }) {
          Circle()
            .width(6).height(6)
            .fill(this.browserAgentConnected ? '#34A853' : (this.barDark ? '#8A9299' : '#929AA3'))
          Text('Agent 浏览器后台运行中')
            .fontSize(12)
            .fontColor(this.barDark ? '#F2F4F5' : '#1F3328')
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .layoutWeight(1)
          Button('查看')
            .height(28).fontSize(12)
            .padding({ left: 12, right: 12 })
            .backgroundColor(this.barDark ? '#344A3E' : '#CFEAD9')
            .fontColor(this.barDark ? '#E6F5EA' : '#173D29')
            .onClick(() => { this.showBrowserTab(); })
          Button('停止')
            .height(28).fontSize(12)
            .padding({ left: 12, right: 12 })
            .backgroundColor(this.barDark ? '#5A3030' : '#F6DCDC')
            .fontColor(this.barDark ? '#FFD4D4' : '#8A1F1F')
            .onClick(() => { this.closeBrowser(); })
        }
        .width('100%')
        .height(this.browserStatusBarHeight())
        .padding({ left: 16, right: 10 })
        .backgroundColor(this.barDark ? '#21382B' : '#E2F2E9')
        .position({ x: 0, y: this.insetTop })
        .zIndex(7)
      }
      if (this.showBrowser) {
        BrowserView({
          control: this.browserControl,
          dark: this.barDark,
          isHostVisible: () => this.browserAvailable(),
          stageLeft: this.browserStageLeft(),
          // 与终端相同：页面坐标以 Web 内容区为原点，沉浸式时 Web 被顶部避让区
          // 下推了 insetTop，浏览器浮层要跟着加同样的偏移。
          stageTop: (this.browserActuallyVisible() ? this.browserClipTop() : 0) + this.insetTop,
          presented: this.browserActuallyVisible(),
          floating: this.browserFloating,
          hostForeground: this.browserHostForeground,
          onSurfaceReady: (ready: boolean) => { this.browserSurfaceReady = ready; },
          stageWidth: this.browserOpenWidth(),
          stageHeight: this.browserOpenHeight(),
          active: this.browserAvailable(),
          sessionId: this.browserSessionId,
          agentConnected: this.browserAgentConnected,
          agentMessage: this.browserAgentMessage,
          onDownloadStarted: () => { this.browserBridge?.onDownloadStarted(); },
          allowIntranet: this.browserAllowIntranet,
          allowAllPrivate: this.browserAllowAllPrivate,
          blockedLocalPort: this.localPortNumber(),
          onStartAgent: () => { this.startBrowserAgent(); },
          onStopAgent: () => { this.stopBrowserAgent('浏览器 Agent 已停止。'); },
          onNavigationFailure: () => {
            if (this.browserBridge) { this.stopBrowserAgent('主页面加载失败，浏览器 Agent 已停止。'); }
          },
          onConfirmPage: () => {
            const confirmed = this.browserBridge?.confirmCurrentPage() === true;
            this.browserAgentMessage = confirmed ?
              '已确认当前页面；后续每次操作仍需单独同意。页面仍可能变化。' :
              '无法恢复：请等待导航开始及页面结束，并确认浏览器和当前会话仍可见。';
          },
          onClose: () => { this.closeBrowserTab(); }
        })
      }
      BrowserConsentView({ control: this.browserConsent })
      // 右侧栏 tab 的终端画面：只铺在页面报上来的矩形上，侧栏和 dock 仍是页面的。
      ForEach(this.shellStages, (stage: ShellStage) => {
        ShellPane({
          stage: stage,
          runtime: this.runtime,
          offsetTop: this.insetTop + this.browserStatusBarHeight(),
          shellHostVisible: this.webReady && !this.webOverlayOpen,
          onClose: () => this.closeShell(stage.owner)
        })
      }, (stage: ShellStage) => stage.owner)
      // 每个 attach 独占屏幕和输入焦点。切换标签只隐藏，重连则从新快照创建屏幕。
      ForEach(this.agentKeys, (key: string) => {
        TerminalView({
          agent: this.agentChannels.get(key) as AgentTerminal,
          stageLeft: this.agentLeft,
          stageTop: this.agentTop + this.insetTop + this.browserStatusBarHeight(),
          stageWidth: this.agentWidth,
          stageHeight: this.agentHeight,
          visible: this.webReady && this.activeAgentKey === key && !this.webOverlayOpen && this.browserHostForeground
        })
      }, (key: string) => key)
    }
    .width('100%')
    .height('100%')
    .onAreaChange((_old: Area, area: Area) => {
      const width = Number(area.width);
      const height = Number(area.height);
      // 切后台/分屏过渡可能短暂上报空窗口，保留最后一个有效尺寸。
      if (!Number.isFinite(width) || !Number.isFinite(height) || width <= 1 || height <= 1) { return; }
      this.stageWidth = width;
      this.stageHeight = height;
      this.browserControl.setVisible(this.browserAvailable());
    })
    // 两种模式都全屏：系统栏区域由外层背景铺满，颜色跟 Web 主题同步；
    // 内容自己的留白由 insetTop/insetBottom 负责，不能用安全区再挤一次。
    .backgroundColor(this.barBg)
    .expandSafeArea(
      [SafeAreaType.SYSTEM, SafeAreaType.KEYBOARD],
      [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
  }
}
