//gcc -O3 msu1conv.c -o msu1conv.exe
#include <stdio.h>
#include <stdlib.h>
#include <fcntl.h>
#include <stdint.h>
#include <string.h>

uint16_t tilemap[28][18];

void preparetilemap(void) {
  uint16_t x, y;
  uint16_t tilecnt = 0;
  for(y=0; y<18; y+=2) {
    for(x=0; x<28; x++) {
      tilemap[x][y] = tilecnt;
      tilemap[x][y+1] = tilecnt + 0x10;
      tilecnt++;
      if(!(tilecnt & 0xf)) tilecnt += 0x10;
    }
  }
}

void converttile(char *in, char *out, uint8_t x, uint8_t y) {
  uint32_t srctilestart = (x*8)+(y*8*224);
  uint32_t tgttilestart = tilemap[x][y]*64;

  char *tin = in + srctilestart;
  char *tout = out + tgttilestart;

  memset(tout, 0, 64);

  int px, py;
  for(py = 0; py < 8; py++) {
    for(px = 0; px < 8; px++) {
      tout[ 0+2*py] |= ((tin[px+224*py] & 0x01) << 7) >> px;
      tout[ 1+2*py] |= ((tin[px+224*py] & 0x02) << 6) >> px;
      tout[16+2*py] |= ((tin[px+224*py] & 0x04) << 5) >> px;
      tout[17+2*py] |= ((tin[px+224*py] & 0x08) << 4) >> px;
      tout[32+2*py] |= ((tin[px+224*py] & 0x10) << 3) >> px;
      tout[33+2*py] |= ((tin[px+224*py] & 0x20) << 2) >> px;
      tout[48+2*py] |= ((tin[px+224*py] & 0x40) << 1) >> px;
      tout[49+2*py] |= ((tin[px+224*py] & 0x80) << 0) >> px;
    }
  }
}

void convertpalette(char *in, char *out) {
  uint16_t tgtcol;
  int pc;
  uint8_t r, g, b;
  for(pc = 0; pc < 256; pc++) {
    b = in[pc*3+0];
    g = in[pc*3+1];
    r = in[pc*3+2];
    tgtcol = ((b & 0xf8) << 7) | ((g & 0xf8) << 2) | ((r & 0xf8) >> 3);
    out[pc*2+0] = tgtcol & 0xff;
    out[pc*2+1] = tgtcol >> 8;
  }
}

void readflip(FILE *in, char *inbuf) {
  int y;
  for(y=0; y<144; y++) {
    fread(inbuf+224*(143-y), 224, 1, in);
  }
}

int main(int argc, char **argv) {
  // --- 参数解析与帧率控制白名单 (双制式极限晶振对齐版) ---
  uint16_t tick = 16683; // 默认 NTSC 29.97 档位
  
  if (argc >= 3 && strcmp(argv[1], "-f") == 0) {
      // NTSC 阵营
      if (strcmp(argv[2], "29.968353") == 0) {
          tick = 16683;
      } else if (strcmp(argv[2], "23.974682") == 0) {
          tick = 20854;
      } else if (strcmp(argv[2], "14.984176") == 0) {
          tick = 33367;
      } else if (strcmp(argv[2], "11.987341") == 0) {
          tick = 41708;
      } 
      // PAL 阵营
      else if (strcmp(argv[2], "25.003489") == 0) {
          tick = 19996;
      } else if (strcmp(argv[2], "20.002791") == 0) {
          tick = 24995;
      } else if (strcmp(argv[2], "12.501744") == 0) {
          tick = 39992;
      } else if (strcmp(argv[2], "10.001395") == 0) {
          tick = 49990;
      } 
      else {
          printf("Warning: Unsupported precision FPS '%s'. Defaulting to tick 16683.\n", argv[2]);
          tick = 16683;
      }
  }

  preparetilemap();
  uint16_t x, y;
  
  char inbuf[32256], outbuf[32512];
  char inpal[768], outpal[512];

  FILE *in, *out;
  int fileno = 0;
  int processed_frames = 0; 
  uint16_t numcolors;
  char filename[80];
  out = fopen("out.msu", "wb");
  
  // 占位文件头
  uint8_t dummy_header[5] = {0};
  fwrite(dummy_header, 1, 5, out); 
  
  while(1) {
    // --- 【核心防呆：4GB 物理极限熔断】 ---
    if (processed_frames >= 130055) {
        printf("\n======================================================\n");
        printf("[ERROR] FATAL 4GB LIMIT REACHED!\n");
        printf("The video has reached the MSU-1/FAT32 physical limit.\n");
        printf("Truncating automatically at frame 130055 to prevent corruption.\n");
        printf("======================================================\n\n");
        break; // 强制截断，跳出循环执行安全保存
    }

    memset(inbuf, 0, sizeof(inbuf));
    memset(outbuf, 0, sizeof(outbuf));
    memset(inpal, 0, sizeof(inpal));
    memset(outpal, 0, sizeof(outpal));

    sprintf(filename, "%08d.tga", fileno++);
    if((in = fopen(filename, "rb")) == NULL) {
      if(fileno == 1) continue;
      else break;
    }
    
    fseek(in, 5, SEEK_SET);
    fread(&numcolors, 2, 1, in);
    fseek(in, 18, SEEK_SET);
    fread(inpal, numcolors * 3, 1, in);
    
    readflip(in, inbuf);
    fclose(in);
    
    for(y=0; y<18; y++) {
      for(x=0; x<28; x++) {
        converttile(inbuf, outbuf, x, y);
      }
    }
    fwrite(outbuf, 32512, 1, out);
    
    convertpalette(inpal, outpal);
    fwrite(outpal, 512, 1, out);
    
    processed_frames++; 
  }
  
  // --- 24位帧数计算与 5 字节动态头部写入 ---
  uint8_t header[5];
  header[0] = processed_frames & 0xff;          
  header[1] = (processed_frames >> 8) & 0xff;   
  header[2] = (processed_frames >> 16) & 0xff;  
  header[3] = tick & 0xff;                      
  header[4] = (tick >> 8) & 0xff;               

  fseek(out, 0, SEEK_SET);
  fwrite(header, 1, 5, out);
  fclose(out);
  
  printf("==========================================\n");
  printf("%d images processed successfully.\n", processed_frames);
  printf("Target threshold (tick): %d\n", tick);
  printf("==========================================\n");
  
  return 0;
}