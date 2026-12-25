// Glowharp poster collection. Run from repo root with Node and sharp 0.34.5.
// Everything below is vector geometry, including the grain's underlying image.
const sharp = require('sharp');
const {writeFileSync} = require('node:fs');
const posters = [
 ['dune','9d3433 ff9353 ffd88e 6d1826'],
 ['coast','674688 fb797e ffd794 351948'],
 ['skyline','433287 b687fb ffaa7c 271650'],
 ['isles','32a6ca 95f3e6 ffd3b1 11435d'],
 ['spire','a91848 ff5841 ffd771 571631'],
 ['lake','354892 90befe ffa68e 222e61'],
 ['desk','682d20 de8a3c ffe4a0 271627'],
 ['lantern','8e2828 fb9843 ffd996 451525'],
 ['flowers','4c9fcb bfeaff ffe99e 273967'],
 ['alps','6c8f81 f9f690 ffb579 293f4c'],
 ['arch','ae6033 ffc165 ffe4a5 743423'],
 ['grove','b44818 faa630 ffe188 57202e'],
 ['flowers','5b36aa c27bf5 ffdc8e 311449'],
 ['gem','aa326c ff8fb4 fcf895 4d1646'],
 ['isles','8972c4 ecc3d8 ffd9b4 3c447c'],
 ['balloon','576fde b5d5ff ffc571 3c316b'],
 ['reef','003a83 00cebf b9ff64 012744'],
 ['portal','261572 8b25f3 ff7e53 130832'],
 ['skyline','281963 d421ae 5fffff 180638'],
 ['gem','0d2583 20ecde ff2078 170e51'],
 ['ribbons','223ea4 23ccec ffe755 091240'],
 ['portal','082d67 0bedff ff5c4a 100a34'],
 null,
 ['grove','808e5d fcb870 fff0c6 353831'],
 ['lake','b18a67 ffdf94 fff3e6 4a4153']
];
async function draw([theme, colors], id) {
 const [a,b,c,k] = colors.split(' ').map(hex=>'#'+hex);
 let seed = 113 + id*47;
 const r = () => (seed = (Math.imul(seed,1664525)+1013904223)>>>0)/2**32;
 const sun = 455 + (id%3)*45, height = 165 + id%4*25;
 let svg = '<svg xmlns="http://www.w3.org/2000/svg" width="1140" height="600" viewBox="0 0 950 500">';
 function gradient(name,colors,dir='x2="0" y2="1"'){
   svg += '<linearGradient id="'+name+'" '+dir+'>'+colors.map((v,i)=>'<stop offset="'+i/(colors.length-1)+'" stop-color="'+v+'"/>').join('')+'</linearGradient>';
 }
 gradient('sky',[a,b,c]); gradient('land',[b,a,k]); gradient('water',[c,b,a,k]);
 gradient('neon',[c,b,a],'x2="1" y2="0.6"');
 svg+='<radialGradient id="halo"><stop stop-color="'+c+'"/><stop offset="1" stop-color="'+c+'" stop-opacity="0"/></radialGradient>';
 const path=(d,f,o=1)=>svg+='<path d="'+d+'" fill="'+f+'" opacity="'+o+'"/>';
 const circle=(x,y,r,f,o=1)=>svg+='<circle cx="'+x+'" cy="'+y+'" r="'+r+'" fill="'+f+'" opacity="'+o+'"/>';
 const rect=(x,y,w,h,f,o=1)=>svg+='<rect x="'+x+'" y="'+y+'" width="'+w+'" height="'+h+'" fill="'+f+'" opacity="'+o+'"/>';
 const stroke=(d,f,w,o=1)=>svg+='<path d="'+d+'" stroke="'+f+'" stroke-width="'+w+'" fill="none" opacity="'+o+'"/>';
 const group=(transform,fn)=>{svg+='<g transform="'+transform+'">';fn();svg+='</g>'};
 const repeat=(n,fn)=>{for(let i=0;i<n;i++)fn(i)};
 const sky='url(#sky)', land='url(#land)', halo='url(#halo)', neon='url(#neon)',water='url(#water)',milk='#fff9dd';
 rect(0,0,950,500,sky);
 circle(sun,height,340,halo,.92);
 repeat(90,()=>circle(950*r(),230*r(),.3+1.3*r(),milk,.55*r()));
 function ridge(y,f,amp=55,rough=8){
   let d='M-5 550';
   const phase=r()*6;
   for(let x=-5;x<965;x+=10)d+='L'+x+' '+(y+amp*(Math.sin(phase+x*.013)*.35+Math.sin(3*phase+x*.006)*.6)+rough*r());
   path(d+'V550Z',f);
 }
 function forest(y,h,n){
   repeat(n,()=>{
     const x=950*r(),s=h*(.25+r()*.75);
     group('translate('+x+' '+y+') scale('+s/100+')',()=>{
       path('M0 -100l12 35 -6 -3 13 29 -9 -4 17 36 -27 -6 -27 6 17 -36 -9 4 13 -29 -6 3Z',k);
       rect(-2,-16,4,22,k)
     })
   })
 }
 function pool(y){
   rect(0,y,950,500-y,water);
   repeat(340,()=>{const t=r(),x=sun+(r()-.5)*(50+t*155);rect(x,y+t*(500-y),1+r()*38,.8+r()*2.3,milk,.66*r())});
   repeat(190,()=>rect(950*r(),y+(500-y)*r(),10+76*r(),.8,k,.18));
 }
 function birds(x,y){
   repeat(5,i=>group('translate('+(x+i*29)+' '+(y+35*r())+') scale('+(.35+r()*.55)+')',()=>stroke('M-16 -6Q-6 -7 0 1Q7 -8 18 -7',k,2.4)))
 }
 if(['dune','coast','lake','alps','isles','spire','grove','balloon'].includes(theme)){
   circle(sun,height,id===24?117:74,milk,.95);
   repeat(12,()=>rect(950*r()-90,80+150*r(),40+145*r(),1+r()*3,c,.4));
   if(theme==='dune'||theme==='coast'){
     if(theme==='coast') pool(247);
     repeat(5,i=>group('translate(0 '+(i*41)+')',()=>{
       path(i%2?'M-10 260 Q250 130 480 260T970 215V530H-10Z':'M-10 240Q245 375 494 240T970 242V530H-10Z',i===4?k:land,.58+i*.1);
       stroke('M-10 240Q245 375 494 240T970 242',c,2,.55)
     }));birds(285,130)
   } else if(theme==='grove'){
     ridge(280,a);ridge(345,k);
     repeat(33,()=>{const x=950*r();if(Math.abs(x-sun)<105)return;const y=105+r()*150;
       path('M'+x+' '+y+'l-6 360h16Z',k);
       repeat(15,()=>circle(x+55*r()-22,y+68*r()-40,15+35*r(),[a,b,k,c][Math.floor(r()*4)],.64))
     });forest(477,99,75);birds(398,104)
   } else {
     ridge(240,a,85,14);
     if(theme==='alps'||theme==='spire'){
       path('M100 370L326 207L368 223L492 64L602 209L639 180L883 384Z',land);
       path('M492 64L428 255L467 215L441 317L603 210Z',k,.58);
       path('M492 64L420 157L461 136L446 171L492 121L531 157Z',c)
     }
     ridge(292,k,50);
     if(theme==='balloon'){
       group('translate(411 144)',()=>{circle(0,0,81,k);path('M-72 37Q0 172 72 37Z',k);
         repeat(5,i=>{let w=78-i*15;path('M0 -81C'+w*1.6+' -75 '+w+' 54 0 106C-'+w+' 54 -'+w*1.6+' -75 0 -81',i%2?a:c)});rect(-10,112,20,15,k)})
     } else {
       pool(301);
       if(theme==='isles') {
         path('M412 340h135l-19 14h-93Z M482 337V196L419 337Z',k);
         path('M487 209L534 333H487Z',milk)
       } else if(theme==='lake')forest(304,id===24?36:80,90)
     }
     ridge(446,k,65);birds(600,117)
   }
 } else if(theme==='flowers'){
   for(let i=0;i<14;i++){
     const x=i===13?473:r()*950,y=i===13?203:100+r()*340,s=i===13?1.15:.24+r()*.64;
     stroke('M'+x+' '+y+'q-85 120 35 460',k,5,.74);
     group('translate('+x+' '+y+') scale('+s+')',()=>{
       repeat(10,j=>group('rotate('+j*36+')',()=>path('M0 0C-133 -155 107 -131 0 0',j%2?water:neon,.96)));
       circle(0,0,29,k);repeat(80,()=>circle(38*r()-19,38*r()-19,r()*2.5,c))
     })
   }
 } else if(theme==='desk'||theme==='arch'||theme==='lantern'){
   rect(0,0,950,500,k,.66);
   if(theme==='arch'){
     repeat(7,i=>{let w=340-i*44;path('M'+(475-w)+' 500V340a'+w+' '+w+' 0 0 1 '+w*2+' 0V500Z',i%2?water:land)});
     circle(475,302,42,milk)
   } else if(theme==='desk'){
     path('M435 128L185 500H813L521 128Z',land);circle(478,185,65,c);
     rect(475,0,6,150,k);path('M350 181Q475 -34 600 181Z',k);
     rect(0,376,950,124,k);path('M281 323Q365 293 474 358Q553 293 672 323L638 379H326Z',milk);
     path('M474 358Q551 293 672 323L638 379H474Z',b)
   } else {
     repeat(19,i=>{const x=i===18?450:950*r(),y=i===18?176:60+350*r(),s=i===18?1:.18+r()*.46;
       group('translate('+x+' '+y+') scale('+s+')',()=>{circle(0,0,182,halo);rect(-2,-1200,4,1200,k);circle(0,0,61,c);repeat(8,j=>rect(-57,-46+j*13,114,2,a,.5));rect(-27,54,54,14,k);rect(-26,-68,52,14,k);rect(-2,62,4,68,b)})})
   }
 } else if(theme==='skyline'){
   circle(sun,height,110,c);repeat(14,i=>rect(sun-115,height+i*8,230,1+i*.28,a,.75));
   repeat(3,i=>{repeat(45,()=>{let x=950*r(),y=258+110*r()-Math.abs(x-475)*.38+i*50;
     rect(x,y,25+45*r(),500-y,[a,k,k][i],.85);rect(x+9,y-25,2,26,k);
     repeat(30,()=>rect(x+5+Math.floor(r()*5)*5,y+6+Math.floor(20*r())*9,2,4,c,.85*r()))})});
   if(id===18)repeat(220,()=>{let x=950*r(),y=500*r();stroke('M'+x+' '+y+'l-9 26',c,1,.22)})
 } else if(theme==='reef'){
   rect(0,0,950,500,land);
   repeat(19,()=>{const x=r()*950;path('M'+x+' 0l-250 500h160Z',c,.08)});
   repeat(50,i=>group('translate('+(180+600*r())+' '+(95+r()*190)+') scale('+(.3+r())+')',()=>path('M0 0Q16 -13 35 0L45 -8V8L35 0Q16 13 0 0',i%4?k:c,.8)));
   repeat(80,()=>{const x=950*r();stroke('M'+x+' 530q-60 -95 '+(r()*100-70)+' '+(-r()*220),k,r()*12,.7)})
 } else {
   rect(0,0,950,500,k);circle(475,213,380,halo,.42);
   if(theme==='portal'){
     repeat(15,i=>group('translate(475 215) scale('+Math.pow(.86,i)+') rotate('+(id===17?0:i*7)+')',()=>{
       stroke(id===17?'M0 -340L380 300H-380Z':'M-330 -330H330V330H-330Z',i%2?neon:sky,12)
     }))
   } else if(theme==='gem'){
     repeat(32,i=>group('translate(475 207) rotate('+i*11.25+')',()=>path('M0 0L-80 -202L54 -114Z',i%2?neon:water,.86)));
     circle(475,207,60,halo)
   } else {
     repeat(72,i=>stroke('M-30 '+(350-i*2)+' C280 '+(-300+8*i)+' 560 '+(940-i*12)+' 990 '+(44+5*i),neon,3.4,.94))
   }
   repeat(150,()=>circle(950*r(),450*r(),1.7*r(),milk,.64))
 }
 const {data,info}=await sharp(Buffer.from(svg+'</svg>')).removeAlpha().raw().toBuffer({resolveWithObject:true});
 for(let i=0;i<data.length;i+=3){
   const noise=10*(r()-.5);
   for(let j=i;j<i+3;j++)data[j]=Math.max(0,Math.min(255,data[j]+noise))
 }
 const out=await sharp(data,{raw:info}).jpeg({quality:88}).toBuffer();
 writeFileSync('Shared/Gallery.xcassets/gallery'+id+'.imageset/cover.jpg',out);
}
(async()=>{for(const [id,entry] of posters.entries())if(entry)await draw(entry,id)})();
