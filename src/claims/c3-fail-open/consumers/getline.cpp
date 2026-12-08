#include <fstream>
#include <iostream>
#include <string>

int main(int argc, char **argv)
{
	std::ifstream in(argv[1]);
	std::string line;
	int n = 0;

	while (std::getline(in, line))
		if (line[0] != '#')
			n++;
	std::cout << "std::getline: " << n << " lines, eof=" << in.eof() << " bad=" << in.bad() << "\n";
	return 0;
}
