#include "view.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static uint32_t pixels[SIDE*SIDE], icon[117*117];
#define TILE 372
static uint32_t sheet[4*TILE*4*TILE];

#ifdef _WIN32
#include <windows.h>
/* Använd Windows typsnitt och PNG-kodare i datorprovet. */
typedef struct { UINT32 version; void *debug; BOOL thread,codecs; } Startup;
extern int WINAPI GdiplusStartup(ULONG_PTR *,const Startup *,void *);
extern void WINAPI GdiplusShutdown(ULONG_PTR);
extern int WINAPI GdipCreateBitmapFromScan0(int,int,int,int,BYTE *,void **);
extern int WINAPI GdipSaveImageToFile(void *,const WCHAR *,const CLSID *,void *);
extern int WINAPI GdipDisposeImage(void *);

static HDC dc;
static HFONT fonts[64];
static int typeset(const char *s, int px, const Label *l) {
    if (!fonts[px]) fonts[px]=CreateFontW(-px,0,0,0,FW_NORMAL,0,0,0,DEFAULT_CHARSET,
        OUT_DEFAULT_PRECIS,CLIP_DEFAULT_PRECIS,ANTIALIASED_QUALITY,DEFAULT_PITCH,L"Segoe UI");
    SelectObject(dc,fonts[px]);
    WCHAR w[TEXT_SIZE];
    int n=MultiByteToWideChar(CP_UTF8,0,s,-1,w,TEXT_SIZE)-1;
    SIZE size={0};
    GetTextExtentPoint32W(dc,w,n,&size);
    if (l) {
        uint32_t c=l->color;
        SetTextColor(dc,RGB(c>>16,c>>8,c));
        TextOutW(dc,l->x-size.cx/2,l->y-size.cy/2,w,n);
    }
    return size.cx;
}
static int measure(const char *s,int px) { return typeset(s,px,NULL); }

static void draw_labels(const View *v) {
    BITMAPINFO info={0};
    info.bmiHeader.biSize=sizeof(BITMAPINFOHEADER);
    info.bmiHeader.biWidth=SIDE;
    info.bmiHeader.biHeight=-SIDE;
    info.bmiHeader.biPlanes=1;
    info.bmiHeader.biBitCount=32;
    void *bits;
    HBITMAP image=CreateDIBSection(dc,&info,DIB_RGB_COLORS,&bits,NULL,0);
    HGDIOBJ old=SelectObject(dc,image);
    memcpy(bits,pixels,sizeof pixels);
    Label labels[LABELS];
    view_labels(v,measure,labels);
    for (int i=0;i<LABELS;i++) {
        Label *l=labels+i;
        if (*l->text) typeset(l->text,l->px,l);
    }
    GdiFlush();
    memcpy(pixels,bits,sizeof pixels);
    SelectObject(dc,old);
    DeleteObject(image);
}

static void save(const char *name,uint32_t *p,int n) {
    static const CLSID png={0x557cf406,0x1a04,0x11d3,{0x9a,0x73,0x00,0x00,0xf8,0x1e,0xf3,0x2e}};
    WCHAR path[256];
    swprintf(path,256,L"%hs.png",name);
    void *bitmap=NULL;
    if (GdipCreateBitmapFromScan0(n,n,n*4,0x22009,(BYTE*)p,&bitmap) ||
        GdipSaveImageToFile(bitmap,path,&png,NULL)) {
        fprintf(stderr,"Kunde inte spara %s\n",name);
        exit(1);
    }
    GdipDisposeImage(bitmap);
}
#else
static int measure(const char *s,int px) { return (int)strlen(s)*px/2; }
static void draw_labels(const View *v) { (void)v; }
static void save(const char *name,uint32_t *p,int n) {
    char path[128];
    snprintf(path,sizeof path,"%s.bmp",name);
    FILE *f=fopen(path,"wb");
    if (!f) exit(1);
    uint32_t bmp[]={54+4*n*n,0,54,40,n,-n,0x200001,0,0,0,0,0,0};
    fwrite("BM",1,2,f);
    fwrite(bmp,sizeof bmp,1,f);
    fwrite(p,4,n*n,f);
    fclose(f);
}
#endif

static View v={.linked=true,.hint=true,.code="1234"};
static int tile;
static void picture(const char *name, Phase phase, float t, float level, const char *text) {
    v.phase=phase;
    view_message(&v,text,measure);
    Motion m={.pose=view_figure(&v),.time=t,.energy=level};
    for (int i=0;i<SIDE*SIDE;i++) pixels[i]=BLACK;
    figure_draw(pixels,SIDE,&m);
    view_marks(pixels,SIDE,&v,t,0,level,true);
    draw_labels(&v);
    save(name,pixels,SIDE);
    if (tile>=16) return;
    for (int y=0;y<SIDE;y++) for (int x=0;x<SIDE;x++) {
        int dx=x-180,dy=y-180;
        if (dx*dx+dy*dy<180*180)
            sheet[(tile/4*TILE+y+6)*4*TILE+tile%4*TILE+x+6]=pixels[y*SIDE+x];
    }
    ++tile;
}

int main(void) {
#ifdef _WIN32
    ULONG_PTR token;
    Startup startup={.version=1};
    if (GdiplusStartup(&token,&startup,NULL)) return 1;
    dc=CreateCompatibleDC(NULL);
    SetBkMode(dc,TRANSPARENT);
#endif
    for (size_t i=0;i<sizeof sheet/sizeof *sheet;i++) sheet[i]=0xff272626;
    picture("start",IDLE,.52f,0,NULL);
    picture("lyssnar",TALK,1,.68f,NULL);
    picture("tanker",THINK,.51f,0,"Söker på webben");
    picture("svar",RESULT,0,0,"Från stationen tar det ungefär en kvart att gå till hotellet. Vill du att jag visar vägen?");
    v.count=6;
    v.thread[0]=(Thread){'0','.',"Allt"};
    v.thread[1]=(Thread){'1','*',"Rom i februari"};
    v.thread[2]=(Thread){'2','?',"Sälja cykeln"};
    v.thread[3]=(Thread){'3','+',"Helgens utflykt"};
    v.thread[4]=(Thread){'4','.',"Bokklubben"};
    v.thread[5]=(Thread){'5','.',"Trädgården"};
    picture("tradar",LIST,.3f,0,NULL);
    v.current=v.thread[1];
    picture("trad",IDLE,2.4f,0,NULL);
    picture("forslag",CARD,.7f,0,"Ska jag lägga till ett besök på Galleria Borghese på lördag klockan 10?");
    v.choice=0x11;
    picture("val",DECIDE,.4f,.72f,NULL);
    picture("notis",INFO,.3f,0,"Tåget går från spår 7. Det är dags att gå.");
    picture("delsvar",STREAM,.75f,0,"Det finns två direkttåg på morgonen. Det första");
    picture("langt",RESULT,0,0,"På lördagen öppnar museet klockan 9. Gå genom parken efter frukost, så hinner du se trädgården innan det blir mycket folk. Köp gärna biljetter i förväg.");
    picture("fel",PROBLEM,.6f,0,"Ge Stämma tillgång till mikrofonen i klockans inställningar.");
    picture("vantar",WAIT,0,0,NULL);
    picture("kod",CODE,.7f,0,NULL);
    strcpy(v.code,"123456");
    picture("verifiera",VERIFY,.81f,0,NULL);
    v.hint=false;
    v.current=v.thread[0];
    picture("vila",IDLE,.15f,0,NULL);
    save("oversikt",sheet,4*TILE);
    strcpy(v.code,"1234");
    picture("bekrafta",CONFIRM,1,0,NULL);
    picture("mobil",MORE,0,0,"Det här behöver du göra i mobilen.");
    picture("soker",SCAN,1.3f,0,NULL);
    picture("skickar",FLUSH,2,0,NULL);
    picture("hamtar",FETCH,3.8f,0,NULL);
    for (int i=0;i<SIDE*SIDE;i++) pixels[i]=BLACK;
    Motion mark={.pose={.y=175.5f,.radius=150,.still=1}};
    figure_draw(pixels,SIDE,&mark);
    for (int y=0;y<117;y++) for (int x=0;x<117;x++) {
        unsigned r=0,g=0,b=0;
        for (int j=0;j<3;j++) for (int i=0;i<3;i++) {
            uint32_t c=pixels[(y*3+j)*SIDE+x*3+i+4];
            r+=(c>>16)&255; g+=(c>>8)&255; b+=c&255;
        }
        icon[y*117+x]=BLACK|(r/9<<16)|(g/9<<8)|(b/9);
    }
    save("ikon",icon,117);
#ifdef _WIN32
    DeleteDC(dc);
    for (int i=0;i<64;i++) if (fonts[i]) DeleteObject(fonts[i]);
    GdiplusShutdown(token);
#endif
    return 0;
}
