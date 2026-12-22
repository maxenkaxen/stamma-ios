#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <math.h>
#include <stdio.h>
#include <string.h>
#include "voice.h"
#include "view.h"
#include "link.h"

static Voice voice;
static uint8_t packet[VOICE_PACKET], second[VOICE_PACKET];

static void reference(void) {
    const int16_t pcm[]={0,1,-1,50,-100,2000,-32768,32767,0,2345,-987,10000,-1,123,123,123};
    const uint8_t expected[]={0x10,0x79,0x7f,0x7f,0x7a,0x7f,0x0a,0x08};
    for (int i=0;i<2;++i) {
        voice_reset(&voice);
        voice_push(&voice,pcm,3);
        voice_push(&voice,pcm+3,13);
        voice_finish(&voice);
        assert(voice.produced==sizeof expected);
        assert(!memcmp(voice.bytes,expected,sizeof expected));
        assert(voice.level>0 && voice.level<=1);
    }
    voice_reset(&voice);
    voice_push(&voice,pcm,15);
    voice_finish(&voice);
    assert(voice.produced==8 && voice.bytes[7]==8);
}

static void stream(unsigned mtu) {
    int16_t data[513];
    for (int i=0;i<513;++i) data[i]=(int16_t)(i*127-32768);
    voice_reset(&voice);
    assert(voice_packet(&voice,mtu,packet)==1 && packet[0]==1);
    voice_ack(&voice,1);
    assert(!voice_packet(&voice,mtu,packet));
    size_t position=0, seq=0;
    const int rounds=(int)(VOICE_CAPACITY*2/513+20);
    for (int j=0;j<=rounds;++j) {
        if (j==rounds) voice_finish(&voice);
        else voice_push(&voice,data,513);
        size_t len;
        while ((len=voice_packet(&voice,mtu,packet))) {
            assert(len<=VOICE_PACKET && len<=mtu-3);
            assert(voice_packet(&voice,mtu,second)==len && !memcmp(second,packet,len));
            if (packet[0]==3) assert(len==1 && j==rounds && position==VOICE_CAPACITY);
            else {
                assert(len>2 && packet[0]==2 && packet[1]==(uint8_t)seq);
                assert(!memcmp(voice.bytes+position,packet+2,len-2));
                position+=len-2;
                ++seq;
            }
            voice_ack(&voice,len);
        }
    }
    assert(position==VOICE_CAPACITY && voice.finished && seq>256);
}

static void utf8(void) {
    char out[32];
    const uint8_t sample[]="  Åä\n  ö  \xf0\x9f\x98\x80 \xc3";
    text_clean(out,sizeof out,sample,sizeof sample-1);
    assert(!strcmp(out,"Åä ö \xf0\x9f\x98\x80"));
    assert(text_clean(out,5,sample,sizeof sample-1)==4 && !strcmp(out,"Åä"));
    const uint8_t broken[]={'a',0xed,0xa0,0x80};
    assert(text_clean(out,sizeof out,broken,sizeof broken)==1 && !strcmp(out,"a"));
    assert(!text_clean(out,0,NULL,0));
}

static void meter(void) {
    int16_t block[320];
    voice_reset(&voice);
    for (int i=0;i<320;++i) block[i]=510;
    voice_push(&voice,block,320);
    assert(voice.level==0 && voice.crest==0);
    for (int i=0;i<320;++i) block[i]=(i&1) ? 370 : 650;
    voice_push(&voice,block,320);
    float quiet=voice.level;
    assert(quiet>.32f && quiet<.72f);
    for (int i=0;i<320;++i) block[i]=(i&1) ? -5200 : 5200;
    voice_push(&voice,block,320);
    float loud=voice.level;
    assert(loud>quiet+.18f && loud<=1);
    memset(block,0,sizeof block);
    for (int i=0;i<12;++i) voice_push(&voice,block,320);
    assert(voice.level<.03f && voice.crest==loud);
    voice_reset(&voice);
    assert(voice.level==0 && voice.peak==0 && voice.crest==0);
}

static void replies(void) {
    Inbox box={0};
    char text[TEXT_SIZE], full[TEXT_SIZE];
    LinkEvent event;
    const char kinds[]="TSFNVABCWPL";
    for (int i=0;i<MESSAGE_COUNT;i++) {
        char first[]="xH\xc3", second[]="X\xa4r";
        first[0]=kinds[i]+32;
        second[0]=kinds[i];
        assert(receive_part(&box,first,3,&event,text)==WAITING);
        assert(receive_part(&box,second,3,&event,text)==COMPLETE);
        assert(event==(LinkEvent)i && !strcmp(text,"Här"));
    }
    assert(receive_part(&box,"pGammal",7,&event,text)==WAITING);
    assert(receive_part(&box,"n1|Hej|",7,&event,text)==WAITING);
    begin_request(&box,1);
    assert(receive_part(&box,"PNy",3,&event,text)==COMPLETE && !strcmp(text,"Ny"));
    assert(receive_part(&box,"NHej",4,&event,text)==COMPLETE && !strcmp(text,"1|Hej|Hej"));
    assert(receive_part(&box,"K1",2,&event,text)==COMPLETE && event==KNOCK);
    assert(receive_part(&box,"H",1,&event,text)==INVALID);
    assert(receive_part(&box,"pEn ",4,&event,text)==WAITING);
    assert(receive_part(&box,"WSöker",7,&event,text)==COMPLETE && event==WORKING);
    assert(receive_part(&box,"Presa",5,&event,text)==COMPLETE && !strcmp(text,"En resa"));
    assert(receive_part(&box,"P1234",5,&event,text)==COMPLETE && event==PARTIAL && !strcmp(text,"1234"));
    assert(receive_part(&box,"S",1,&event,text)==COMPLETE && !*text);
    memset(full,'x',sizeof full);
    full[0]='C';
    assert(receive_part(&box,full,sizeof full,&event,text)==COMPLETE && strlen(text)==511);
    full[0]='c';
    assert(receive_part(&box,full,sizeof full,&event,text)==WAITING);
    assert(receive_part(&box,"cx",2,&event,text)==INVALID);
    assert(receive_part(&box,"C1234567890abcdefA",18,&event,text)==INVALID);
    assert(receive_part(&box,"C1234567890abcdefA",18,&event,text)==COMPLETE);
    assert(proposal_valid(text));
    assert(!proposal_valid("1234567890abcdef") && !proposal_valid("1234567890abcdef  "));
    assert(!proposal_valid("1234567890abcdegX"));
    char too_long[TEXT_SIZE+1];
    memset(too_long,'a',TEXT_SIZE);
    too_long[TEXT_SIZE]=0;
    assert(!proposal_valid(too_long));
    assert(receive_part(&box,"Cab\0c",5,&event,text)==INVALID);
    assert(receive_part(&box,"Cabc\xc3",5,&event,text)==INVALID);
    assert(receive_part(&box,"C\xf4\x90\x80\x80",5,&event,text)==INVALID);

    Thread rows[THREADS];
    const char list[]="L0.Allt\n1*Rom i februari\n2?Sälja cykeln\n5+Nytt";
    assert(receive_part(&box,list,sizeof list-1,&event,text)==COMPLETE);
    assert(event==THREAD_LIST && read_threads(rows,text)==4);
    assert(rows[1].state=='*' && rows[2].id=='2' && !strcmp(rows[2].title,"Sälja cykeln"));
    assert(!read_threads(rows,"0.X\n0?Y") && !read_threads(rows,"6.Z"));
    assert(!read_threads(rows,"1.X\n2") && !read_threads(rows,"1-abc"));
    assert(read_threads(rows,"5.X\n3*Y\n4?Z\n2+A\n0.B\n1.C\n")==6);
    for (char id='0';id<='5';id++) {
        assert(command_packet(packet,0x19,NULL,id)==2);
        assert(packet[0]==0x19 && packet[1]==(uint8_t)id);
    }
    assert(!command_packet(packet,0x19,NULL,'6'));
    const uint8_t one[]={0x10,0x13,0x14,0x18,0x1a};
    for (size_t i=0;i<sizeof one;i++)
        assert(command_packet(packet,one[i],NULL,0)==1 && packet[0]==one[i]);
    for (uint8_t c=0x11;c<=0x12;c++) {
        assert(!command_packet(packet,c,"0",0));
        assert(!command_packet(packet,c,"0123456789ABCDE!",0));
        assert(command_packet(packet,c,"0123456789ABCDEF",0)==17);
        assert(packet[0]==c && !memcmp(packet+1,"0123456789ABCDEF",16));
    }
}

static int measure(const char *s,int px) {
    int w=0;
    for (;*s;s++) if ((*s&0xc0)!=0x80) w+=px/2;
    return w;
}

static void pages(void) {
    View v={.phase=CARD};
    Label labels[LABELS];
    char block[TEXT_SIZE];
    for (int i=0;i<510;i+=2) memcpy(block+i,"å",2);
    block[510]='!'; block[511]=0;
    view_message(&v,block,measure);
    assert(view_pages(&v)>=2);
    int end=0;
    for (v.page=0;v.page<view_pages(&v);v.page++) {
        view_labels(&v,measure,labels);
        assert((v.page+1==view_pages(&v))==(!strcmp(labels[ROWS].text,"Välj svar")));
        for (int i=0;i<ROWS;i++) {
            size_t n=strlen(labels[i].text);
            assert(text_valid((const uint8_t*)labels[i].text,n));
            assert(!memcmp(block+end,labels[i].text,n));
            end+=(int)n;
        }
    }
    assert(end==511);
    memset(block,'\n',511);
    view_message(&v,block,measure);
    assert(v.lines==511 && v.line[511]==511);
    v.phase=LIST;
    v.count=read_threads(v.thread,"0.A\n1*B\n2?C\n3+D\n4.E\n5.F");
    view_labels(&v,measure,labels);
    for (int i=0;i<6;i++) assert(thread_at(&v,labels[1+i].x,labels[1+i].y)==i);
    assert(thread_at(&v,180,30)<0);
    assert(!choice_ready(0x11,254,207,false,.1,100,115));
    assert(!choice_ready(0x11,254,207,true,1,100,115));
    assert(!choice_ready(0x11,106,207,false,1,100,115));
    assert(!choice_ready(0x11,254,207,false,1,115,115));
    assert(choice_ready(0x12,106,207,false,.85,114,115));
    assert(!choice_at(180,207) && choice_at(106,207)==0x12 && choice_at(254,207)==0x11);
}

static uint32_t pixels[SIDE*(SIDE+2)];
static void clean(void) {
    for (int y=0;y<SIDE;y++) for (int x=0;x<SIDE;x++) pixels[y*(SIDE+2)+x]=BLACK;
}

static void animation(void) {
    View v={.phase=IDLE};
    Motion m={.pose=view_figure(&v)};
    for (int frame=0;frame<300;frame++) {
        if (frame==60) v.phase=TALK;
        if (frame==120) v.phase=THINK;
        if (frame==180) v.phase=CARD;
        if (frame==240) v.phase=RESULT;
        clean();
        bool moving=figure_step(&m,view_figure(&v),1.f/30,frame%17/16.f);
        if (frame==299) assert(!moving);
        if (frame<240) assert(moving);
        Rect b=figure_draw(pixels,SIDE+2,&m);
        int white=0,clay=0,edges=0;
        for (int y=0;y<SIDE;y++) {
            for (int x=0;x<SIDE;x++) {
                uint32_t c=pixels[y*(SIDE+2)+x];
                if (c==BLACK) continue;
                assert(y>=b.y && y<b.y+b.h && x>=b.x && x<b.x+b.w);
                if (c==CREAM) ++white;
                else if (c==CLAY) ++clay;
                else ++edges;
            }
        }
        assert(white>100 && clay>1000 && edges>80);
        view_marks(pixels,SIDE+2,&v,m.time,0,1,true);
        for (int y=0;y<SIDE;y++)
            assert(!pixels[y*(SIDE+2)+SIDE] && !pixels[y*(SIDE+2)+SIDE+1]);
    }
    v.phase=THINK;
    m.pose=view_figure(&v);
    static uint32_t previous[sizeof pixels/sizeof *pixels];
    for (int i=0;i<150;i++) {
        clean();
        m.time=i/30.f;
        figure_draw(pixels,SIDE+2,&m);
        assert(memcmp(previous,pixels,sizeof pixels));
        memcpy(previous,pixels,sizeof pixels);
    }
}

int main(void) {
    meter();
    reference();
    stream(23); stream(185); stream(247); stream(517);
    utf8();
    replies();
    pages();
    animation();
    puts("Godkänt för ljud 60 s, MTU, UTF-8, BLE, trådar, förslag, sidor och figur");
    return 0;
}
