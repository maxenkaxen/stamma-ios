/* Stararna. Bara den vakna urtavlan animeras. */
(function () {
    'use strict';
    var canvas = document.getElementById('clock');
    var ctx = canvas.getContext('2d', {alpha:false});
    var tau = 2 * Math.PI, sin = Math.sin, cos = Math.cos;
    var seed = 6291;
    function random() {
        seed = (1664525 * seed + 1013904223) >>> 0;
        return seed / 4294967296;
    }
    function ease(x) {
        x = Math.max(0, Math.min(1, x));
        return x*x*(3-2*x);
    }
    function two(x) { return x < 10 ? '0'+x : String(x); }
    var day = ['SÖN','MÅN','TIS','ONS','TOR','FRE','LÖR'];
    var month = ['JAN','FEB','MAR','APR','MAJ','JUN','JUL','AUG','SEP','OKT','NOV','DEC'];

    // Varje båge delar upp sig i lika täta, individuella fågelspår.
    var drawings = [
        '25 1  49 1 49 28  49 61 49 61  49 88 25 88  1 88 1 61  1 28 1 28  1 1 25 1',
        '9 17  30 1 30 1  30 88 30 88',
        '2 21  4 1 25 1  49 1 49 23  49 35 37 47  1 87 1 87  50 87 50 87',
        '2 13  11 1 25 1  48 1 48 22  48 42 23 42  50 42 50 65  50 88 25 88  8 88 1 75',
        '41 88  41 2 41 2  0 62 0 62  53 62 53 62',
        '46 2  6 2 6 2  4 42 4 42  13 34 25 34  49 34 49 60  49 88 25 88  8 88 1 74',
        '44 10  38 1 26 1  1 1 1 46  1 88 25 88  49 88 49 62  49 37 25 37  3 37 1 60',
        '1 2  50 2 50 2  16 88 16 88',
        '25 42  3 42 3 21  3 1 25 1  47 1 47 21  47 42 25 42  1 42 1 65  1 88 25 88  49 88 49 65  49 42 25 42',
        '6 79  12 88 24 88  49 88 49 44  49 1 25 1  1 1 1 27  1 52 25 52  47 52 49 29'
    ];
    function glyph(source) {
        var p = source.trim().split(/\s+/).map(Number);
        var x = p[0], y = p[1], lastX=x, lastY=y, next=0, dots=[];
        for (var i=2; i<p.length; i+=4) {
            for (var j=1; j<=48; j++) {
                var t=j/48, q=1-t;
                var xx=x*q*q+2*q*t*p[i]+t*t*p[i+2];
                var yy=y*q*q+2*q*t*p[i+1]+t*t*p[i+3];
                var dx=xx-lastX, dy=yy-lastY;
                var len=Math.sqrt(dx*dx+dy*dy);
                if (len>0) {
                    while (next<len) {
                        dots.push([lastX+dx*next/len,lastY+dy*next/len,dx/len,dy/len]);
                        next+=2.05;
                    }
                    next-=len;
                }
                lastX=xx; lastY=yy;
            }
            x=p[i+2]; y=p[i+3];
        }
        return {points:p, dots:dots};
    }
    var digits=drawings.map(glyph), flock=[], marks=[];
    for (var i=0;i<320;i++) {
        flock.push({u:random(),height:random()+random()-1,depth:random(),pace:.028+random()*.045});
        marks.push([random(),random(),random()*tau]);
    }
    var ambient=false, frame=0, since=0, opening=0, errorUntil=0, previous='', changed=[0,0,0,0];
    var locations=[48,109,201,262];
    var white=['#fafbff','#fffcf4','#fff4e3','#e9efff'];
    var tint=['#c8d8ff','#f4e3c9','#ffcf98','#c4cefa'];

    function number(digit,index,phase,amount,ink) {
        var g=digits[digit], p=g.points, x=locations[index], y=114;
        ctx.beginPath(); ctx.moveTo(x+p[0],y+p[1]);
        for (var i=2;i<p.length;i+=4) ctx.quadraticCurveTo(x+p[i],y+p[i+1],x+p[i+2],y+p[i+3]);
        ctx.strokeStyle=ink;
        ctx.globalAlpha=ambient ? .68:.34+.35*amount;
        ctx.lineWidth=ambient?1.6:2.1;
        ctx.stroke();
        if (ambient) return;
        for (var k=0;k<3;k++) {
            ctx.globalAlpha=(.46+.25*k)*(.75+.25*amount);
            ctx.lineWidth=1.1+k*.59;
            ctx.beginPath();
            for (var j=k;j<g.dots.length;j+=3) {
                var a=g.dots[j], r=marks[(j+index*59)%marks.length];
                var drift=sin(phase*1.25+r[2])*(k===0?2.45:.72);
                var dx=(r[0]-.5)*3.2+drift, dy=(r[1]-.5)*2.8;
                var px=x+a[0]+dx, py=y+a[1]+dy;
                var z=(1-amount)*(1+r[0]*.5);
                px+=(180-px+85*sin(r[2]+phase))*z;
                py+=(244-py+26*cos(phase+r[2]))*z;
                ctx.moveTo(px,py);
                ctx.lineTo(px+a[2]*(2.2+r[1]*1.6)+.45,py+a[3]*(2.2+r[0]*1.6)-.3);
            }
            ctx.stroke();
        }
    }

    function wave(time,period,open) {
        var speed=[.76,1,1.14,.58][period], t=time*speed;
        var mx=180+39*sin(t*.48+period), my=248+8*cos(t*.89)-75*open;
        var radius=9+1.1*sin(1.7*t)+5*open;
        var halo=ctx.createRadialGradient(mx,my,0,mx,my,46);
        halo.addColorStop(0,tint[period]);halo.addColorStop(.24,'rgba(249,250,255,.19)');
        halo.addColorStop(1,'rgba(218,229,255,0)');
        ctx.globalAlpha=1;
        ctx.fillStyle=halo;ctx.fillRect(mx-46,my-46,92,92);
        ctx.fillStyle='#fff';ctx.beginPath();ctx.arc(mx,my,radius,0,tau);ctx.fill();
        ctx.strokeStyle=white[period];
        for (var k=0;k<4;k++) {
            ctx.lineWidth=.85+.24*k;
            ctx.globalAlpha=.31+.22*k;
            ctx.beginPath();
            for(var i=k;i<flock.length;i+=4) {
                var f=flock[i], u=((f.u+t*f.pace)%1)*2-1;
                var spread=1-u*u;
                var phi=u*4.8-t*1.06+period*1.7;
                var wave=sin(phi)*12+cos(u*3.4+t*.6)*7;
                var x=180+u*137;
                var y=267-33*u*u+wave+f.height*(12+15*spread+6*sin(phi))+2*sin(t*3+i);
                y-=open*(85+f.depth*65);
                var length=(1.1+2.35*f.depth)*(.28+.72*spread);
                ctx.moveTo(x,y);
                ctx.lineTo(x+length,y+length*(.45*cos(phi)-.42*u+.2*sin(i+t*2)));
            }
            ctx.stroke();
        }
    }
    function render(ms) {
        var date=new Date(), hour=date.getHours();
        var value=two(hour)+two(date.getMinutes());
        var period=hour<6?3:hour<11?0:hour<17?1:hour<21?2:3;
        var secs=ms/1000, open=opening?ease((ms-opening)/340):0;
        ctx.globalAlpha=1;
        ctx.fillStyle='#000';ctx.fillRect(0,0,360,360);
        ctx.save();
        ctx.lineCap='round';ctx.lineJoin='round';
        if (ambient) ctx.translate((date.getMinutes()%5)-2,22+(hour%5)-2);
        else {
            var dateLabel=day[date.getDay()]+'  '+date.getDate()+'  '+month[date.getMonth()];
            ctx.globalAlpha=1-open;
            ctx.font='500 16px Tizen, sans-serif';
            ctx.textAlign='center';
            ctx.fillStyle=tint[period];
            ctx.fillText(errorUntil>ms?'Öppna Butlern':dateLabel,180,76);
        }
        for(var i=0;i<4;i++) {
            if(value[i]!==previous[i]) changed[i]=ms;
            var arrival=ambient?1:ease((ms-Math.max(since,changed[i]))/530);
            number(Number(value[i]),i,secs,arrival*(1-open),white[period]);
        }
        previous=value;
        ctx.globalAlpha=ambient ? .6:(.85+.14*cos(secs*3))*(1-open);
        ctx.fillStyle=white[period];
        for(var k=0;k<2;k++) {
            ctx.beginPath();ctx.arc(180,141+35*k,3.8,0,tau);ctx.fill();
        }
        ctx.restore();
        if(!ambient) wave(secs,period,open);
    }

    function animate(ms) {
        frame=0;
        if (document.hidden || ambient) return;
        render(ms);
        frame=requestAnimationFrame(animate);
    }
    function restart() {
        if (frame) cancelAnimationFrame(frame);
        frame=0; opening=0;
        if (document.hidden) return;
        since=performance.now();
        render(since);
        if (!ambient) frame=requestAnimationFrame(animate);
    }
    function launch() {
        if (opening || ambient || document.hidden) return;
        opening=performance.now();
        function failed() { opening=0; errorUntil=performance.now()+2400; }
        setTimeout(function () {
            if (!opening || document.hidden || ambient) return;
            try {
                tizen.application.launch('se.butlern.charm',function () { opening=0; },failed);
            } catch (_) { failed(); }
        },300);
    }
    canvas.addEventListener('click',launch);
    document.addEventListener('visibilitychange',restart);
    window.addEventListener('ambientmodechanged',function(e) { ambient=e.detail.ambientMode; restart(); });
    window.addEventListener('timetick',function () { if (ambient) render(performance.now()); });
    restart();
}());
