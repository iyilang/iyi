static int ops = 7;
int *here = &ops;
int other(int x) { return x + *here; }
