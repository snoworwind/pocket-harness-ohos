/* Linux test driver for the same two-argument entry that IEC calls. */
extern int iec_wasm_main(int argc, char **argv);

int main(int argc, char **argv)
{
    return iec_wasm_main(argc, argv);
}
