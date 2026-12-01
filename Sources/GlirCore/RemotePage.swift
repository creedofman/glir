import Foundation

/// The phone-friendly remote control page served at /remote.
public enum RemotePage {
    public static let html = #"""
<!doctype html><html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<meta name="theme-color" content="#1c1c1e"><title>Glir Remote</title>
<style>
*{box-sizing:border-box;-webkit-tap-highlight-color:transparent}
body{margin:0;background:#1c1c1e;color:#f2f2f7;font:16px -apple-system,Helvetica,Arial,sans-serif;max-width:520px;margin:auto}
header{padding:14px 16px 0;font-weight:600;color:#8e8e93;font-size:13px;letter-spacing:.08em;text-transform:uppercase}
#cover{width:min(78vw,340px);height:min(78vw,340px);margin:14px auto;display:block;border-radius:10px;background:#2c2c2e;object-fit:cover;box-shadow:0 6px 24px #0008}
#title{font-size:21px;font-weight:700;text-align:center;padding:0 16px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
#sub{color:#8e8e93;text-align:center;padding:2px 16px 8px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.row{display:flex;align-items:center;gap:10px;padding:6px 18px}
input[type=range]{flex:1;accent-color:#0a84ff;height:28px}
.time{font-size:12px;color:#8e8e93;width:40px;font-variant-numeric:tabular-nums}
.btns{display:flex;justify-content:center;align-items:center;gap:26px;padding:6px}
button{background:#2c2c2e;color:#f2f2f7;border:0;border-radius:50%;width:56px;height:56px;font-size:22px}
button:active{background:#3a3a3c}
button.big{width:72px;height:72px;font-size:30px;background:#0a84ff}
#q{width:100%;padding:11px 14px;border-radius:10px;border:0;background:#2c2c2e;color:#fff;font-size:16px}
h3{margin:18px 18px 4px;font-size:13px;color:#8e8e93;text-transform:uppercase;letter-spacing:.06em}
.item{display:flex;align-items:center;gap:8px;padding:9px 18px;border-top:1px solid #2c2c2e}
.item .t{flex:1;min-width:0}.item .t b{display:block;font-weight:500;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.item .t span{color:#8e8e93;font-size:13px;white-space:nowrap;overflow:hidden;text-overflow:ellipsis;display:block}
.item button{width:38px;height:38px;font-size:16px;border-radius:8px}
#err{color:#ff453a;text-align:center;font-size:13px;min-height:16px}
</style></head><body>
<header>Glir Remote</header>
<img id="cover" alt="">
<div id="title">Nothing playing</div><div id="sub"></div>
<div class="row"><span class="time" id="pos">0:00</span><input id="seek" type="range" min="0" max="1000" value="0"><span class="time" id="dur" style="text-align:right">0:00</span></div>
<div class="btns"><button id="prev">&#9198;</button><button class="big" id="play">&#9654;</button><button id="next">&#9197;</button></div>
<div class="row"><span>&#128264;</span><input id="vol" type="range" min="0" max="100" value="80"><span>&#128266;</span></div>
<div id="err"></div>
<div class="row"><input id="q" type="search" placeholder="Search songs" autocomplete="off"></div>
<div id="results"></div>
<h3 id="unh" style="display:none">Up Next</h3><div id="upnext"></div>
<script>
const $=id=>document.getElementById(id);let st={},busy=0,lastCover="";
const fmt=s=>{s=Math.max(0,Math.floor(s||0));return Math.floor(s/60)+":"+String(s%60).padStart(2,"0")};
const esc=s=>String(s).replace(/[&<>"]/g,c=>({"&":"&amp;","<":"&lt;",">":"&gt;",'"':"&quot;"}[c]));
async function api(p,o){try{const r=await fetch(p,o);$("err").textContent="";if(!r.ok)throw new Error(r.status);return await r.json()}catch(e){$("err").textContent="Can't reach Glir ("+e.message+")";return null}}
const cmd=(n,q)=>api("/remote/api/cmd/"+n+(q?"?"+new URLSearchParams(q):""),{method:"POST"}).then(refresh);
async function refresh(){if(Date.now()<busy)return;const s=await api("/remote/api/state");if(!s)return;st=s;
 $("title").textContent=s.title||(s.station?s.station:"Nothing playing");$("sub").textContent=[s.artist,s.album].filter(Boolean).join(" — ")||(s.radioTitle||"");
 $("play").innerHTML=s.playing?"&#9208;":"&#9654;";
 if(!s.live){$("pos").textContent=fmt(s.position);$("dur").textContent=fmt(s.duration);$("seek").value=s.duration?1000*s.position/s.duration:0;$("seek").disabled=false}else{$("pos").textContent="live";$("dur").textContent="";$("seek").disabled=true}
 if(document.activeElement!==$("vol"))$("vol").value=Math.round((s.volume||0)*100);
 const c=s.trackId?"/remote/api/art/"+s.trackId+"?size=600":"";if(c!==lastCover){lastCover=c;$("cover").style.visibility=c?"visible":"hidden";if(c)$("cover").src=c}
 $("unh").style.display=(s.upNext&&s.upNext.length)?"block":"none";
 $("upnext").innerHTML=(s.upNext||[]).map(t=>'<div class="item"><div class="t"><b>'+esc(t.title)+'</b><span>'+esc(t.artist)+'</span></div></div>').join("")}
$("play").onclick=()=>cmd("toggle");$("next").onclick=()=>cmd("next");$("prev").onclick=()=>cmd("prev");
$("vol").oninput=e=>{busy=Date.now()+1500;cmd("volume",{v:e.target.value/100})};
$("seek").onchange=e=>{busy=Date.now()+1500;cmd("seek",{s:(e.target.value/1000)*(st.duration||0)})};
let tm;$("q").oninput=e=>{clearTimeout(tm);tm=setTimeout(search,250)};
async function search(){const q=$("q").value.trim();if(!q){$("results").innerHTML="";return}const r=await api("/remote/api/search?q="+encodeURIComponent(q));if(!r)return;
 $("results").innerHTML=r.map(t=>'<div class="item"><div class="t"><b>'+esc(t.title)+'</b><span>'+esc(t.artist)+' — '+esc(t.album)+'</span></div><button data-p="'+t.id+'">&#9654;</button><button data-n="'+t.id+'">+</button></div>').join("")||'<div class="item"><div class="t"><span>No matches</span></div></div>'}
$("results").onclick=e=>{const b=e.target.closest("button");if(!b)return;if(b.dataset.p)cmd("play",{id:b.dataset.p,q:$("q").value.trim()});if(b.dataset.n){cmd("queue",{id:b.dataset.n});b.textContent="✓"}};
refresh();setInterval(refresh,1500);
</script></body></html>
"""#
}
