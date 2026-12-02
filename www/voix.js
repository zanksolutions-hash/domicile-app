/* Voix naturelle du guidage : synthèse Piper exécutée sur l'appareil.
   Aucun texte ne quitte le téléphone ; seuls les fichiers de la voix sont téléchargés une fois, puis gardés hors connexion. */
import * as ort from 'https://cdn.jsdelivr.net/npm/onnxruntime-web@1.18.0/dist/esm/ort.wasm.min.js';
import {createPiperPhonemize} from 'https://cdn.jsdelivr.net/npm/@diffusionstudio/vits-web@1.0.3/dist/piper-DeOu3H9E.js';

var HF='https://huggingface.co/diffusionstudio/piper-voices/resolve/main/fr/fr_FR/';
var PH='https://cdn.jsdelivr.net/npm/@diffusionstudio/piper-wasm@1.0.0/build/piper_phonemize';
var VOIX={siwis:'siwis/medium/fr_FR-siwis-medium',tom:'tom/medium/fr_FR-tom-medium'};
var CACHE='domicile-voix-v1';
ort.env.wasm.numThreads=1;
ort.env.wasm.wasmPaths='https://cdn.jsdelivr.net/npm/onnxruntime-web@1.18.0/dist/';

var ph=null,cur=null;

/* fichier gardé dans le cache de l'appareil ; au premier passage, téléchargé avec sa progression */
async function get(url,part,prog){
  var c=await caches.open(CACHE),r=await c.match(url);
  if(r)return r.arrayBuffer();
  r=await fetch(url);if(!r.ok)throw new Error('Téléchargement impossible ('+r.status+')');
  var tot=+r.headers.get('content-length')||0,rd=r.body.getReader(),bits=[],n=0;
  for(;;){var x=await rd.read();if(x.done)break;bits.push(x.value);n+=x.value.length;if(prog)prog(part,n,tot)}
  var buf=new Uint8Array(n),o=0;bits.forEach(function(b){buf.set(b,o);o+=b.length});
  try{await c.put(url,new Response(buf))}catch(e){}
  return buf.buffer;
}

async function init(id,prog){
  if(cur&&cur.id===id)return;
  var p=VOIX[id];if(!p)throw new Error('Voix inconnue');
  if(!ph){
    var w=await get(PH+'.wasm','phon',prog),d=await get(PH+'.data','phon',prog);
    ph={mod:await WebAssembly.compile(w),data:d};
  }
  var cfg=JSON.parse(new TextDecoder().decode(await get(HF+p+'.onnx.json','cfg',prog)));
  var model=await get(HF+p+'.onnx','voix',prog);
  var sess=await ort.InferenceSession.create(model,{executionProviders:['wasm']});
  cur={id:id,cfg:cfg,sess:sess};
}

function phonemes(text,voice){
  return new Promise(function(ok,ko){
    createPiperPhonemize({
      print:function(l){try{ok(JSON.parse(l).phoneme_ids)}catch(e){ko(e)}},
      printErr:function(l){if(/error/i.test(l))ko(new Error(l))},
      getPreloadedPackage:function(){return ph.data},
      instantiateWasm:function(imp,cb){WebAssembly.instantiate(ph.mod,imp).then(function(i){cb(i)},ko);return{}},
      locateFile:function(f){return f.endsWith('.wasm')?PH+'.wasm':f.endsWith('.data')?PH+'.data':f}
    }).then(function(m){m.callMain(['-l',voice,'--input',JSON.stringify([{text:text}]),'--espeak_data','/espeak-ng-data'])},ko);
  });
}

async function dire(text){
  var c=cur.cfg,ids=await phonemes(text,c.espeak.voice),inf=c.inference;
  var feed={
    input:new ort.Tensor('int64',BigInt64Array.from(ids.map(BigInt)),[1,ids.length]),
    input_lengths:new ort.Tensor('int64',BigInt64Array.from([BigInt(ids.length)])),
    scales:new ort.Tensor('float32',Float32Array.from([inf.noise_scale,inf.length_scale,inf.noise_w]))
  };
  if(c.speaker_id_map&&Object.keys(c.speaker_id_map).length)feed.sid=new ort.Tensor('int64',BigInt64Array.from([0n]));
  var out=await cur.sess.run(feed);
  return {pcm:out.output.data,rate:c.audio.sample_rate};
}

onmessage=async function(e){
  var m=e.data;
  try{
    if(m.t==='init'){await init(m.id,function(part,n,tot){postMessage({t:'prog',part:part,n:n,tot:tot})});postMessage({t:'ok',q:m.q})}
    else if(m.t==='dire'){var r=await dire(m.text);postMessage({t:'son',q:m.q,pcm:r.pcm,rate:r.rate},[r.pcm.buffer])}
    else if(m.t==='oubli'){cur=null;await caches.delete(CACHE);postMessage({t:'ok',q:m.q})}
  }catch(err){postMessage({t:'err',q:m.q,msg:String(err&&err.message||err)})}
};
