/* Feasibility probe for the Direct3D 8 path (Silent Hill 2). Hidden window. */
#define COBJMACROS
#include <windows.h>
#include <d3d8.h>
#include <stdio.h>
#define CHECK(w,hr) do{HRESULT _h=(hr); if(FAILED(_h)){printf("FAIL %s hr=0x%08lx\n",w,(unsigned long)_h);fflush(stdout);return 1;}}while(0)
struct V{float x,y,z,rhw;DWORD c;};
int main(void){
  WNDCLASSA wc={0}; wc.lpfnWndProc=DefWindowProcA; wc.hInstance=GetModuleHandleA(0); wc.lpszClassName="probe8"; RegisterClassA(&wc);
  HWND w=CreateWindowA("probe8","probe8",WS_OVERLAPPEDWINDOW,0,0,256,256,0,0,wc.hInstance,0);
  IDirect3D8*d=Direct3DCreate8(D3D_SDK_VERSION); if(!d){printf("FAIL Direct3DCreate8\n");return 1;}
  D3DADAPTER_IDENTIFIER8 id; CHECK("GetAdapterIdentifier",IDirect3D8_GetAdapterIdentifier(d,0,D3DENUM_NO_WHQL_LEVEL,&id));
  D3DCAPS8 c; CHECK("GetDeviceCaps",IDirect3D8_GetDeviceCaps(d,0,D3DDEVTYPE_HAL,&c));
  printf("bits=%d adapter=\"%s\" vs=%lx ps=%lx maxtex=%lu\n",(int)sizeof(void*)*8,id.Description,c.VertexShaderVersion&0xffff,c.PixelShaderVersion&0xffff,c.MaxTextureWidth);
  D3DFORMAT t[]={D3DFMT_DXT1,D3DFMT_DXT3,D3DFMT_DXT5}; printf("textures:");
  for(int i=0;i<3;i++) printf(" DXT%d=%s",i*2+1,SUCCEEDED(IDirect3D8_CheckDeviceFormat(d,0,D3DDEVTYPE_HAL,D3DFMT_X8R8G8B8,0,D3DRTYPE_TEXTURE,t[i]))?"yes":"NO"); printf("\n"); fflush(stdout);
  D3DPRESENT_PARAMETERS pp={0}; pp.Windowed=TRUE; pp.SwapEffect=D3DSWAPEFFECT_DISCARD; pp.BackBufferFormat=D3DFMT_X8R8G8B8; pp.BackBufferWidth=pp.BackBufferHeight=64; pp.hDeviceWindow=w; pp.EnableAutoDepthStencil=TRUE; pp.AutoDepthStencilFormat=D3DFMT_D24S8; pp.Flags=D3DPRESENTFLAG_LOCKABLE_BACKBUFFER;
  IDirect3DDevice8*v=0; CHECK("CreateDevice",IDirect3D8_CreateDevice(d,0,D3DDEVTYPE_HAL,w,D3DCREATE_HARDWARE_VERTEXPROCESSING,&pp,&v));
  CHECK("Clear",IDirect3DDevice8_Clear(v,0,0,D3DCLEAR_TARGET|D3DCLEAR_ZBUFFER,0xffff0000,1,0));
  struct V q[3]={{0,0,.5f,1,0xff00ff00},{32,0,.5f,1,0xff00ff00},{0,128,.5f,1,0xff00ff00}};
  CHECK("BeginScene",IDirect3DDevice8_BeginScene(v)); IDirect3DDevice8_SetRenderState(v,D3DRS_LIGHTING,FALSE); IDirect3DDevice8_SetRenderState(v,D3DRS_CULLMODE,D3DCULL_NONE);
  IDirect3DDevice8_SetVertexShader(v,D3DFVF_XYZRHW|D3DFVF_DIFFUSE); CHECK("Draw",IDirect3DDevice8_DrawPrimitiveUP(v,D3DPT_TRIANGLELIST,1,q,sizeof q[0])); IDirect3DDevice8_EndScene(v);
  IDirect3DSurface8*b=0; D3DLOCKED_RECT r; CHECK("GetBackBuffer",IDirect3DDevice8_GetBackBuffer(v,0,D3DBACKBUFFER_TYPE_MONO,&b)); CHECK("LockRect",IDirect3DSurface8_LockRect(b,&r,0,D3DLOCK_READONLY));
  DWORD l=*(DWORD*)((char*)r.pBits+8*r.Pitch+4*4)&0xffffff, k=*(DWORD*)((char*)r.pBits+8*r.Pitch+4*56)&0xffffff; IDirect3DSurface8_UnlockRect(b);
  int ok=l==0x00ff00&&k==0xff0000; printf("inside=%06lx outside=%06lx\n%s\n",l,k,ok?"PASS D3D8 draw is correct":"FAIL wrong pixels"); fflush(stdout); return !ok; }
