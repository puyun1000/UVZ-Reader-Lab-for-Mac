#pragma once
#include <stdint.h>
#include <stdio.h>
// Small subset of PDFium's public C ABI. No Python runtime is used.
void FPDF_InitLibrary(void);
void *FPDF_LoadDocument(const char *, const char *);
void *FPDF_LoadMemDocument64(const void *, size_t, const char *);
void FPDF_CloseDocument(void *);
void *FPDF_LoadPage(void *, int);
void FPDF_ClosePage(void *);
int FPDFPage_CountObjects(void *);
void *FPDFPage_GetObject(void *, int);
int FPDFPageObj_GetType(void *);
int FPDFPageObj_GetBounds(void *, float *, float *, float *, float *);
void *FPDFText_LoadPage(void *);
void FPDFText_ClosePage(void *);
unsigned long FPDFTextObj_GetText(void *, void *, unsigned short *, unsigned long);
int FPDFTextObj_GetFontSize(void *, float *);
int FPDFPage_RemoveObject(void *, void *);
void FPDFPageObj_Destroy(void *);
void *FPDF_NewXObjectFromPage(void *,void *,int);
void FPDF_CloseXObject(void *);
void *FPDF_NewFormObjectFromXObject(void *);
void FPDFPageObj_Transform(void *, double, double, double, double, double, double);
void FPDFPage_InsertObject(void *,void *);
int FPDFPage_GenerateContent(void *);
typedef struct LabFileWriter {
    int version;
    int (*writeBlock)(struct LabFileWriter *, const void *, unsigned long);
    FILE *file;
} LabFileWriter;
int FPDF_SaveAsCopy(void *,LabFileWriter *,unsigned long);
static inline int labPDFWrite(LabFileWriter *writer, const void *data, unsigned long size) {
    return fwrite(data,1,size,writer->file)==size;
}
static inline int labPDFSave(void *document, const char *path) {
    FILE *file=fopen(path,"wbx");
    if (!file) return 0;
    LabFileWriter writer={1,labPDFWrite,file};
    int ok=FPDF_SaveAsCopy(document,&writer,2);
    return fclose(file)==0 && ok;
}
void *FPDF_CreateNewDocument(void);
int FPDF_GetPageCount(void *);
int FPDF_ImportPages(void *,void *,const char *,int);
int FPDFText_CountChars(void *);
int FPDFText_GetText(void *,int,int,unsigned short *);
