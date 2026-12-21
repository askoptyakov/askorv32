/*
 *****************************************************************************************************************
 * @file		sections.lds
 * @author		Alexander Koptyakov
 * @device		GOWIN GW1NR-9
 * @brief		Linking script for MCU boot from and run in IMEM
 ******************************************************************************************************************
 */
 
 
ENTRY(start) 		 /* Точка входа */

_stack_size = 0x800; /* Требуемый объем стека: 2 КБ. Стек лежит сразу над .data/.bss и растёт вниз - при переполнении затирает константы (.rodata в DMEM) */

MEMORY 				 /* Определение типа и размера памяти */
{
    IMEM : ORIGIN = 0x00000000, LENGTH = DEFINED(__askorv_imem64) ? 64K : 32K   /* Расположение и ширина памяти инструкций IMEM */
    DMEM : ORIGIN = 0x10000000, LENGTH = 32K   /* Расположение и ширина памяти данных     DMEM */
}

SECTIONS {			/* Описание секций памяти */
    .text :
    {
        . = ALIGN(4);
        KEEP(*(.text.init))    /* start.S: точка входа по адресу 0 */
        KEEP(*(.text.vectors)) /* start.S: таблица векторов прерываний (выравнивание 128 байт) */
        *(.text)           /* .text sections (code) */
        *(.text*)          /* .text* sections (code) */
        /* Константы (.rodata) - в DMEM, секция .data: ядро гарвардское, загрузки (lw/lb)
           читают только память данных, из IMEM константу прочитать нельзя */
        
        . = ALIGN(4);
    	_etext = .;
    } >IMEM
    
    .data : AT (LOADADDR(.text) + LENGTH(IMEM))
    {
        . = ALIGN(4);
        _sdata = .; 
        *(.rodata)         /* .rodata sections (constants, strings, etc.) */
        *(.rodata*)        /* .rodata* sections (constants, strings, etc.) */
        *(.srodata)        /* .rodata sections (constants, strings, etc.) */
        *(.srodata*)       /* .rodata* sections (constants, strings, etc.) */
        *(.data)           /* .data sections */
        *(.data*)          /* .data* sections */
        *(.sdata)           /* .sdata sections */
        *(.sdata*)          /* .sdata* sections */
        
        . = ALIGN(4);
    	_edata = .;
    	PROVIDE(__global_pointer$ = _sdata + 0x7F0);
    } >DMEM
     
    .bss :
    {
        . = ALIGN(4);
        _sbss = .;         /* define a global symbol at bss start; used by startup code */
        *(.bss)
        *(.bss*)
        *(.sbss)
        *(.sbss*)
        *(COMMON)

        . = ALIGN(4);
        _ebss = .;         /* define a global symbol at bss end; used by startup code */
    } >DMEM
    
	.stack :
	{
	  . = ALIGN(16);
	  PROVIDE(_sstack = .);
	  . = _stack_size;
	  . = ALIGN(16);
	  PROVIDE(_estack = .);
	} >DMEM
    
}

/* Legacy projects share a 16 KiB RTOS limit and a 32 KiB IMEM window.
   For 64 KiB the IMEM region limits code and moves the data image to 0x10000. */
ASSERT(!DEFINED(__askorv_freertos) || DEFINED(__askorv_imem64) || SIZEOF(.text) <= 16K,
       "FreeRTOS firmware exceeds the common 16 KiB instruction memory limit")
ASSERT(!DEFINED(__askorv_freertos) || _estack <= ORIGIN(DMEM) + 8K,
       "FreeRTOS data, heap and stacks exceed 8 KiB DMEM")
PROVIDE(__freertos_irq_stack_top = _estack);
